import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class SkillsUpkeeper implements Upkeeper {
  final String? homeDirOverride;
  final ProcessRunner? _customRunner;

  SkillsUpkeeper({this.homeDirOverride, ProcessRunner? processRunner})
    : _customRunner = processRunner;

  Future<ProcessResult> _run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => _customRunner != null
      ? _customRunner(executable, arguments)
      : Process.run(
          executable,
          arguments,
          workingDirectory: workingDirectory,
          environment: environment == null
              ? extendedPathEnvironment()
              : {...extendedPathEnvironment(), ...environment},
        );

  @override
  String get id => 'skills';

  @override
  String get displayName => 'Agent Skills';

  @override
  Future<bool> isSupported() async {
    try {
      final home = _homeDir();
      final configured =
          Directory(p.join(home, '.agents', 'skills')).existsSync() ||
          File(p.join(home, '.agents', '.skill-lock.json')).existsSync();
      if (!configured) return false;
      final result = await _run('which', ['npx']);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  String _homeDir() =>
      homeDirOverride ?? Platform.environment['HOME'] ?? Directory.current.path;

  @override
  Future<UpkeepStatus> check() async {
    try {
      final home = _homeDir();
      if (!Directory(p.join(home, '.agents')).existsSync()) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.skipped,
          summary: 'No .agents directory found',
        );
      }

      final stale = await staleSkills(home);
      final dirty = await uncommittedSkillFiles(home);

      if (needsReconciliation(home)) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.outdated,
          summary: 'Agent skills symlinks need reconciliation',
          details: [...?stale, ...dirty],
        );
      }

      if ((stale != null && stale.isNotEmpty) || dirty.isNotEmpty) {
        return _buildTriageStatus(stale ?? const [], dirty);
      }

      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.upToDate,
        summary: stale == null
            ? 'Agent skills present (check skipped)'
            : 'Agent skills up to date',
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception checking agent skills',
        errorMessage: e.toString(),
      );
    }
  }

  UpkeepStatus _buildTriageStatus(List<String> stale, List<String> dirty) {
    final hasStale = stale.isNotEmpty;
    final hasDirty = dirty.isNotEmpty;
    final summary = switch ((hasStale, hasDirty)) {
      (true, true) =>
        'Agent skills have upstream updates and uncommitted changes '
            '(${dirty.length} file(s))',
      (true, false) => 'Agent skills have upstream updates available',
      (false, _) =>
        'Agent skills have uncommitted changes in ~/.dotfiles '
            '(${dirty.length} file(s))',
    };
    final actionHint = switch ((hasStale, hasDirty)) {
      (true, true) => 'dot status / upkeep update skills',
      (true, false) => 'upkeep update skills',
      (false, _) => 'dot status',
    };
    return UpkeepStatus(
      upkeeperId: id,
      displayName: displayName,
      state: UpkeepState.needsTriage,
      summary: summary,
      details: [...stale, ...dirty],
      actionHint: actionHint,
    );
  }

  @override
  Future<UpkeepResult> update({
    bool verbose = false,
    bool syncUpstream = false,
  }) async {
    try {
      final home = _homeDir();
      if (!syncUpstream) {
        reconcileSymlinks(home);
        final dirty = await uncommittedSkillFiles(home);
        final dirtySuffix = dirty.isNotEmpty
            ? ' (${dirty.length} uncommitted/untracked file(s) in ~/.agents/)'
            : '';
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: true,
          message: 'Reconciled agent skill symlinks$dirtySuffix',
        );
      }

      // 1. Run global skills update (npx --yes skills update -g -y) using an
      //    ephemeral npm cache so upkeep does not leave stale entries in
      //    ~/.npm/_npx.
      final tempNpxCache = Directory.systemTemp.createTempSync(
        'upkeep_npx_cache_',
      );
      final ProcessResult proc;
      try {
        proc = await _run(
          'npx',
          ['--yes', 'skills', 'update', '-g', '-y'],
          environment: {'npm_config_cache': tempNpxCache.path},
        );
      } finally {
        if (tempNpxCache.existsSync()) {
          try {
            tempNpxCache.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
      final success = proc.exitCode == 0;

      // 2. Normalize .agents/.skill-lock.json (pin updatedAt -> installedAt,
      //    strip machine-local lastSelectedAgents)
      normalizeSkillLock(home);

      // 3. Reconcile symlinks in ~/.claude/skills/ and ~/.gemini/
      reconcileSymlinks(home);

      // 4. Report any uncommitted/untracked files under .agents in ~/.dotfiles
      final dirty = await uncommittedSkillFiles(home);
      final dirtySuffix = dirty.isNotEmpty
          ? ' (${dirty.length} uncommitted/untracked file(s) in ~/.agents/)'
          : '';

      if (success) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: true,
          message: 'Successfully updated agent skills$dirtySuffix',
        );
      } else {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'Failed to update agent skills$dirtySuffix',
          errorMessage: proc.stderr.toString().trim(),
        );
      }
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Failed to run npx skills update',
        errorMessage: e.toString(),
      );
    }
  }

  /// Lists GitHub-sourced skills whose `.skill-lock.json` hash differs from
  /// the skill folder's tree SHA on the source repo's default branch.
  ///
  /// Returns `null` when the lock file is absent or a source can't be
  /// verified. This deliberately avoids `npx skills check`, which is an alias
  /// of `update` and so can install skills during a read-only audit.
  @visibleForTesting
  Future<List<String>?> staleSkills(String home) async {
    final lockFile = File(p.join(home, '.agents', '.skill-lock.json'));
    if (!lockFile.existsSync()) return null;

    final lock =
        jsonDecode(lockFile.readAsStringSync()) as Map<String, dynamic>;
    final skills = lock['skills'] as Map<String, dynamic>;
    final treesBySource = <String, Map<String, String>?>{};
    final stale = <String>[];
    var anyFailed = false;

    for (final MapEntry(key: name, value: entry) in skills.entries) {
      final skill = entry as Map<String, dynamic>;
      if (skill['sourceType'] != 'github') continue;

      final source = skill['source'] as String;
      if (!treesBySource.containsKey(source)) {
        final fetched = await _fetchTreeShas(source);
        treesBySource[source] = fetched;
        if (fetched == null) {
          anyFailed = true;
          warnDiagnostic(
            'skills',
            'Failed to fetch GitHub tree for $source; skipping its skills',
          );
        }
      }
      final trees = treesBySource[source];
      if (trees == null) continue;

      final skillPath = skill['skillPath'];
      if (skillPath is! String || skillPath.isEmpty) continue;

      final folder = p.posix.dirname(skillPath);
      final upstreamHash = trees[folder];
      if (upstreamHash == null) {
        if (folder != '.') {
          stale.add('$name: missing from $source at $folder');
        }
      } else if (upstreamHash != skill['skillFolderHash']) {
        stale.add('$name: update available from $source');
      }
    }
    return stale.isEmpty && anyFailed ? null : stale;
  }

  /// Maps directory paths to tree SHAs at the default branch of [source], or
  /// returns `null` when GitHub can't provide the complete tree.
  ///
  /// Includes the root tree SHA under `'.'` when present in the API response.
  Future<Map<String, String>?> _fetchTreeShas(String source) async {
    final result = await _run('gh', [
      'api',
      'repos/$source/git/trees/HEAD?recursive=1',
    ]);
    if (result.exitCode != 0) return null;

    final response =
        jsonDecode(result.stdout.toString()) as Map<String, dynamic>;
    if (response['truncated'] == true) return null;

    final rootSha = response['sha'];
    return {
      if (rootSha is String) '.': rootSha,
      for (final node in response['tree'] as List<dynamic>)
        if ((node as Map<String, dynamic>)['type'] == 'tree')
          node['path'] as String: node['sha'] as String,
    };
  }

  /// Pins `updatedAt` to `installedAt` and strips machine-local
  /// `lastSelectedAgents` in `.agents/.skill-lock.json` so `npx skills`
  /// metadata churn does not dirty `~/.dotfiles` across machines.
  @visibleForTesting
  void normalizeSkillLock(String home) {
    final lockFile = File(p.join(home, '.agents', '.skill-lock.json'));
    if (!lockFile.existsSync()) return;
    try {
      final raw = lockFile.readAsStringSync();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final skills = decoded['skills'];
      if (skills is! Map<String, dynamic>) return;

      var changed = decoded.remove('lastSelectedAgents') != null;
      for (final entry in skills.values) {
        if (entry is Map<String, dynamic>) {
          final installedAt = entry['installedAt'];
          if (installedAt is String && entry['updatedAt'] != installedAt) {
            entry['updatedAt'] = installedAt;
            changed = true;
          }
        }
      }

      if (changed) {
        final normalized = const JsonEncoder.withIndent('  ').convert(decoded);
        if (normalized != raw) {
          lockFile.writeAsStringSync(normalized);
        }
      }
    } catch (_) {
      // Ignore malformed lockfile; leave untouched for git/user inspection.
    }
  }

  /// Returns modified or untracked files under `.agents` in `~/.dotfiles`
  /// using `git status --porcelain -u -- .agents`.
  @visibleForTesting
  Future<List<String>> uncommittedSkillFiles(String home) async {
    final gitDir = p.join(home, '.dotfiles');
    if (!Directory(gitDir).existsSync()) return const [];
    try {
      final proc = await Process.run('git', [
        '--git-dir=$gitDir',
        '--work-tree=$home',
        'status',
        '--porcelain',
        '-u',
        '--',
        '.agents',
      ], workingDirectory: home);
      if (proc.exitCode != 0) return const [];
      return proc.stdout
          .toString()
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Whether any agent-integration target is missing skill links or holds
  /// dangling ones. Exposed for testing; drive with a temp home directory.
  @visibleForTesting
  bool needsReconciliation(String home) {
    final agentsSkillsDir = Directory(p.join(home, '.agents', 'skills'));
    if (!agentsSkillsDir.existsSync()) return false;
    final claudeSkillsDir = Directory(p.join(home, '.claude', 'skills'));
    final claudeNeeds =
        claudeSkillsDir.existsSync() &&
        (_hasMissingLinks(agentsSkillsDir, claudeSkillsDir) ||
            _hasDanglingLinks(claudeSkillsDir, skipPrefix: 'core.gc-'));
    return claudeNeeds || _geminiNeedsReconciliation(home, agentsSkillsDir);
  }

  /// Creates missing skill links and prunes dangling ones across Claude and
  /// Gemini agent integration targets under [home].
  void reconcileSymlinks(String home) {
    final agentsSkillsDir = Directory(p.join(home, '.agents', 'skills'));
    if (!agentsSkillsDir.existsSync()) return;

    // 1. Claude skills: relative links from ~/.claude/skills.
    final claudeSkillsDir = Directory(p.join(home, '.claude', 'skills'));
    if (claudeSkillsDir.existsSync()) {
      _createMissingLinks(
        agentsSkillsDir,
        claudeSkillsDir,
        (name, _) => '../../.agents/skills/$name',
      );
      _pruneDanglingLinks(claudeSkillsDir, skipPrefix: 'core.gc-');
    }

    final geminiDir = Directory(p.join(home, '.gemini'));
    if (!geminiDir.existsSync()) return;

    // 2. Global user-plugin skills: absolute links.
    final userPluginSkillsDir = Directory(
      p.join(geminiDir.path, 'config', 'plugins', 'user-plugin', 'skills'),
    );
    if (userPluginSkillsDir.existsSync()) {
      _createMissingLinks(
        agentsSkillsDir,
        userPluginSkillsDir,
        (_, skillDir) => skillDir.path,
      );
      _pruneDanglingLinks(userPluginSkillsDir);
    }

    // 3. Antigravity IDE links into the user plugin.
    final ideDir = Directory(p.join(geminiDir.path, 'antigravity-ide'));
    final configUserPlugin = Directory(
      p.join(geminiDir.path, 'config', 'plugins', 'user-plugin'),
    );
    if (ideDir.existsSync() && configUserPlugin.existsSync()) {
      _ensureLink(
        p.join(ideDir.path, 'skills'),
        p.join(configUserPlugin.path, 'skills'),
      );
      Directory(p.join(ideDir.path, 'plugins')).createSync(recursive: true);
      _ensureLink(
        p.join(ideDir.path, 'plugins', 'user-plugin'),
        configUserPlugin.path,
      );
    }

    // 4. Clean up or symlink `~/.gemini/config/skills/` entries dropped by
    // `npx skills update` (which defaults to plain directory copies under
    // Antigravity when run inside Jetski).
    _reconcileGeminiConfigSkills(geminiDir, agentsSkillsDir);
  }
}

/// Whether Gemini already loads `~/.agents/skills` via `user-plugin/skills`
/// or `~/.gemini/config/skills.json` (which allows JSONC `//` comments).
bool _hasExternalGeminiSkillsConfig(Directory geminiDir) {
  if (Directory(
    p.join(geminiDir.path, 'config', 'plugins', 'user-plugin', 'skills'),
  ).existsSync()) {
    return true;
  }
  final skillsJson = File(p.join(geminiDir.path, 'config', 'skills.json'));
  if (!skillsJson.existsSync()) return false;
  final stripped = skillsJson.readAsStringSync().replaceAllMapped(
    RegExp(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/'),
    (m) => m[0]!.startsWith('"') ? m[0]! : '',
  );
  try {
    final decoded = jsonDecode(stripped);
    if (decoded is! Map<String, dynamic>) return false;
    final entries = decoded['entries'];
    if (entries is! List<dynamic>) return false;
    return entries.any((entry) {
      if (entry is! Map<String, dynamic>) return false;
      if (entry['disabled'] == true || entry['enabled'] == false) return false;
      final path = entry['path'];
      if (path is! String) return false;
      final normalized = p.posix.normalize(path);
      return normalized == '.agents/skills' ||
          normalized.endsWith('/.agents/skills');
    });
  } on FormatException {
    return false;
  }
}

/// Whether [link] inside [dir] is a dangling symlink targeting
/// [agentsSkillsDir]. Unrelated symlinks (such as corp depot links) return
/// `false`.
bool _isDanglingAgentsSkillLink(
  Link link,
  Directory dir,
  Directory agentsSkillsDir,
) {
  final targetPath = link.targetSync();
  final resolvedTarget = p.isAbsolute(targetPath)
      ? p.normalize(targetPath)
      : p.normalize(p.join(dir.path, targetPath));
  if (!p.isWithin(agentsSkillsDir.path, resolvedTarget)) return false;
  return FileSystemEntity.typeSync(resolvedTarget) ==
      FileSystemEntityType.notFound;
}

/// Whether `~/.gemini/config/skills/` holds shadows or dangling `.agents`
/// links that need reconciliation.
bool _geminiConfigSkillsNeedsReconciliation(
  Directory geminiDir,
  Directory agentsSkillsDir,
) {
  final configSkillsDir = Directory(p.join(geminiDir.path, 'config', 'skills'));
  if (!configSkillsDir.existsSync()) return false;

  final agentSkillNames = {
    for (final d in _skillDirs(agentsSkillsDir)) p.basename(d.path),
  };
  final externalConfig = _hasExternalGeminiSkillsConfig(geminiDir);

  for (final entity in configSkillsDir.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (agentSkillNames.contains(name)) {
      if (externalConfig || entity is Directory) return true;
    } else if (entity is Link &&
        _isDanglingAgentsSkillLink(entity, configSkillsDir, agentsSkillsDir)) {
      return true;
    }
  }
  return false;
}

void _deleteEntity(FileSystemEntity entity) {
  if (entity is Directory) {
    entity.deleteSync(recursive: true);
  } else {
    entity.deleteSync();
  }
}

/// Reconciles `~/.gemini/config/skills/` entries matching `~/.agents/skills/`:
/// - When `skills.json` loads `.agents/skills` or `user-plugin/skills` exists,
///   deletes both plain-directory copies and symlinks matching `.agents/skills`
///   so `skills.json` exclusions and canonical skill updates are not shadowed.
/// - Otherwise (standalone non-corp Antigravity), replaces plain-directory
///   copies with symlinks pointing at `~/.agents/skills/<name>`.
/// Unrelated entries (such as corp depot symlinks) are never modified.
void _reconcileGeminiConfigSkills(
  Directory geminiDir,
  Directory agentsSkillsDir,
) {
  final configSkillsDir = Directory(p.join(geminiDir.path, 'config', 'skills'));
  if (!configSkillsDir.existsSync()) return;

  final agentSkillPaths = {
    for (final d in _skillDirs(agentsSkillsDir)) p.basename(d.path): d.path,
  };
  final externalConfig = _hasExternalGeminiSkillsConfig(geminiDir);

  for (final entity in configSkillsDir.listSync(followLinks: false)) {
    final canonicalPath = agentSkillPaths[p.basename(entity.path)];
    if (canonicalPath == null) {
      if (entity is Link &&
          _isDanglingAgentsSkillLink(
            entity,
            configSkillsDir,
            agentsSkillsDir,
          )) {
        entity.deleteSync();
      }
      continue;
    }
    if (externalConfig) {
      _deleteEntity(entity);
    } else if (entity is Directory) {
      entity.deleteSync(recursive: true);
      Link(entity.path).createSync(canonicalPath);
    }
  }
}

/// Whether any `.gemini` target (user-plugin skills, antigravity IDE, or
/// `~/.gemini/config/skills` shadows) needs reconciliation.
bool _geminiNeedsReconciliation(String home, Directory agentsSkillsDir) {
  final geminiDir = Directory(p.join(home, '.gemini'));
  if (!geminiDir.existsSync()) return false;

  if (_geminiConfigSkillsNeedsReconciliation(geminiDir, agentsSkillsDir)) {
    return true;
  }

  final userPluginSkillsDir = Directory(
    p.join(geminiDir.path, 'config', 'plugins', 'user-plugin', 'skills'),
  );
  if (userPluginSkillsDir.existsSync() &&
      (_hasMissingLinks(agentsSkillsDir, userPluginSkillsDir) ||
          _hasDanglingLinks(userPluginSkillsDir))) {
    return true;
  }

  final ideDir = Directory(p.join(geminiDir.path, 'antigravity-ide'));
  final configUserPlugin = Directory(
    p.join(geminiDir.path, 'config', 'plugins', 'user-plugin'),
  );
  return ideDir.existsSync() &&
      configUserPlugin.existsSync() &&
      (_linkMissing(p.join(ideDir.path, 'skills')) ||
          _linkMissing(p.join(ideDir.path, 'plugins', 'user-plugin')));
}

/// Skill directories under `.agents/skills`.
Iterable<Directory> _skillDirs(Directory agentsSkillsDir) =>
    agentsSkillsDir.listSync().whereType<Directory>();

/// Whether no filesystem entity (following nothing) exists at [linkPath].
bool _linkMissing(String linkPath) =>
    FileSystemEntity.typeSync(linkPath, followLinks: false) ==
    FileSystemEntityType.notFound;

/// Whether any skill dir in [agentsSkillsDir] lacks a link in [targetDir].
bool _hasMissingLinks(Directory agentsSkillsDir, Directory targetDir) =>
    _skillDirs(agentsSkillsDir).any(
      (skillDir) =>
          _linkMissing(p.join(targetDir.path, p.basename(skillDir.path))),
    );

/// Links in [dir] whose resolved target no longer exists, skipping names
/// starting with [skipPrefix].
Iterable<Link> _danglingLinks(Directory dir, {String? skipPrefix}) sync* {
  for (final entity in dir.listSync(followLinks: false)) {
    if (entity is! Link) continue;
    if (skipPrefix != null && p.basename(entity.path).startsWith(skipPrefix)) {
      continue;
    }
    final targetPath = entity.targetSync();
    final resolvedTarget = p.isAbsolute(targetPath)
        ? targetPath
        : p.normalize(p.join(dir.path, targetPath));
    if (FileSystemEntity.typeSync(resolvedTarget) ==
        FileSystemEntityType.notFound) {
      yield entity;
    }
  }
}

bool _hasDanglingLinks(Directory dir, {String? skipPrefix}) =>
    _danglingLinks(dir, skipPrefix: skipPrefix).isNotEmpty;

/// Creates a link for each skill dir missing in [targetDir]; [linkTarget]
/// computes the link destination from the skill name and directory.
void _createMissingLinks(
  Directory agentsSkillsDir,
  Directory targetDir,
  String Function(String name, Directory skillDir) linkTarget,
) {
  for (final skillDir in _skillDirs(agentsSkillsDir)) {
    final name = p.basename(skillDir.path);
    final link = Link(p.join(targetDir.path, name));
    if (_linkMissing(link.path)) {
      link.createSync(linkTarget(name, skillDir), recursive: true);
    }
  }
}

void _pruneDanglingLinks(Directory dir, {String? skipPrefix}) {
  for (final link in _danglingLinks(dir, skipPrefix: skipPrefix).toList()) {
    link.deleteSync();
  }
}

/// Creates [linkPath] pointing at [target] unless something already exists.
void _ensureLink(String linkPath, String target) {
  if (_linkMissing(linkPath)) {
    Link(linkPath).createSync(target, recursive: true);
  }
}
