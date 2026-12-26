import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class JsHygieneUpkeeper implements Upkeeper {
  static const defaultNpxMaxAge = Duration(days: 7);
  static const defaultAubeMaxAge = Duration(days: 7);
  static const defaultRepoNodeModulesMaxAge = Duration(days: 14);
  static const _minBundledNpmMajor = 11;
  static const _maxRepoScanDepth = 5;
  static const _rootsConfigFiles = [
    'js_hygiene_roots',
    'js_hygiene_roots.corp',
    'js_hygiene_roots.local',
  ];

  static const _prunedDirNames = {
    '.git',
    '.dart_tool',
    '.symlinks',
    'node_modules',
    'build',
    'out',
    'third_party',
    'dart-sdk',
    'flutter',
    'Pods',
  };

  final String Function()? homeDirOverride;
  final ProcessRunner _processRunner;
  final DateTime Function() _now;
  final Duration npxMaxAge;
  final Duration aubeMaxAge;
  final Duration repoNodeModulesMaxAge;

  JsHygieneUpkeeper({
    this.homeDirOverride,
    ProcessRunner? processRunner,
    DateTime Function()? now,
    this.npxMaxAge = defaultNpxMaxAge,
    this.aubeMaxAge = defaultAubeMaxAge,
    this.repoNodeModulesMaxAge = defaultRepoNodeModulesMaxAge,
  }) : _processRunner = processRunner ?? defaultProcessRunner,
       _now = now ?? DateTime.now;

  @override
  String get id => 'js_hygiene';

  @override
  String get displayName => 'Node & JS Cache Hygiene';

  String _homeDir() => homeDirOverride != null
      ? homeDirOverride!()
      : (Platform.environment['HOME'] ?? Directory.current.path);

  @override
  Future<bool> isSupported() async {
    final home = _homeDir();
    final markers = [
      p.join(home, '.npm'),
      p.join(home, '.cache', 'aube'),
      p.join(home, '.yarn'),
      p.join(home, '.local', 'share', 'mise', 'installs', 'node'),
    ];
    if (markers.any((path) => Directory(path).existsSync())) return true;
    if (_miseNpmToolDirs(home).isNotEmpty) return true;
    if (_findEmsdkDirs(home).isNotEmpty) return true;
    return await _hasExecutable('node') || await _hasExecutable('npm');
  }

  Future<bool> _hasExecutable(String name) async {
    try {
      final res = await _processRunner('which', [name]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<UpkeepStatus> check() async {
    try {
      final home = _homeDir();
      final scan = await _scan(home);
      if (scan.isClean) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.upToDate,
          summary: 'No stale JS caches or orphaned residues found',
        );
      }

      final details = _buildDetails(scan, home);
      final summary = _buildSummary(scan);
      final actionHint = _buildActionHint(scan);

      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: scan.hasAutoCleanable
            ? UpkeepState.outdated
            : UpkeepState.needsTriage,
        summary: summary,
        details: details,
        actionHint: actionHint,
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception auditing Node & JS hygiene',
        errorMessage: e.toString(),
      );
    }
  }

  @override
  Future<UpkeepResult> update({
    bool verbose = false,
    bool cleanup = false,
  }) async {
    try {
      final home = _homeDir();
      final scan = await _scan(home);
      final (:removedParts, :failures) = _executeCleanup(
        scan,
        cleanup: cleanup,
      );
      final remainingTriage = _remainingTriageCount(
        scan,
        cleanedDormant: cleanup,
      );

      if (failures.isNotEmpty) {
        final message = removedParts.isNotEmpty
            ? 'Cleaned ${removedParts.join(', ')}, with ${failures.length} error(s)'
            : 'Failed to clean ${failures.length} JS hygiene item(s)';
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: message,
          errorMessage: failures.join('\n'),
        );
      }

      if (removedParts.isEmpty && remainingTriage > 0) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'Manual triage required: ${_buildSummary(scan)}',
          errorMessage: _buildDetails(scan, home).join('\n'),
        );
      }

      final baseMessage = removedParts.isEmpty
          ? 'No stale JS caches or orphaned residues found'
          : 'Cleaned ${removedParts.join(', ')}';
      final suffix = remainingTriage > 0
          ? ' ($remainingTriage triage item(s) still require review)'
          : '';
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: true,
        message: '$baseMessage$suffix',
      );
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Exception cleaning Node & JS caches',
        errorMessage: e.toString(),
      );
    }
  }

  Future<_JsHygieneScan> _scan(String home) async {
    final now = _now();
    final staleNpxDirs = _findAgedSubdirs(
      Directory(p.join(home, '.npm', '_npx')),
      now.subtract(npxMaxAge),
    );

    final aubeVirtualStore = Directory(
      p.join(home, '.cache', 'aube', 'virtual-store'),
    );
    final candidateAubeDirs = _findAgedSubdirs(
      aubeVirtualStore,
      now.subtract(aubeMaxAge),
    );
    final staleAubeDirs = _filterUnreachableAubeDirs(
      candidateAubeDirs,
      _miseNpmToolDirs(home),
      aubeVirtualStore,
    );

    final danglingMiseNpmLinks = _findDanglingMiseNpmLinks(home);
    final emsdkBundledNpm = _findEmsdkBundledNpm(home);

    final yarnDir = Directory(p.join(home, '.yarn'));
    final orphanedYarnDir =
        yarnDir.existsSync() && !await _hasExecutable('yarn') ? yarnDir : null;

    final laggingBundledNpm = _findLaggingBundledNpm(home);
    final dormantRepoNodeModules = await _findDormantRepoNodeModules(home, now);

    return _JsHygieneScan(
      staleNpxDirs: staleNpxDirs,
      staleAubeDirs: staleAubeDirs,
      danglingMiseNpmLinks: danglingMiseNpmLinks,
      emsdkBundledNpm: emsdkBundledNpm,
      orphanedYarnDir: orphanedYarnDir,
      laggingBundledNpm: laggingBundledNpm,
      dormantRepoNodeModules: dormantRepoNodeModules,
    );
  }

  Future<List<_DormantNodeModules>> _findDormantRepoNodeModules(
    String home,
    DateTime now,
  ) async {
    final roots = _workspaceRoots(home);
    if (roots.isEmpty) return const [];

    final cutoff = now.subtract(repoNodeModulesMaxAge);
    final candidates = <Directory>[];
    for (final root in roots) {
      _collectNodeModulesDirs(root, 0, candidates);
    }

    final seenPaths = <String>{};
    final dormant = <_DormantNodeModules>[];
    for (final dir in candidates) {
      if (!seenPaths.add(p.normalize(dir.path))) continue;
      final stat = dir.statSync();
      if (!stat.modified.isBefore(cutoff)) continue;
      final ageDays = now.difference(stat.modified).inDays;
      dormant.add(await _classifyRepoNodeModules(dir, ageDays));
    }
    dormant.sort((a, b) => a.dir.path.compareTo(b.dir.path));
    return dormant;
  }

  Future<_DormantNodeModules> _classifyRepoNodeModules(
    Directory dir,
    int ageDays,
  ) async {
    final parent = dir.parent.path;
    final hasPackageJson = File(p.join(parent, 'package.json')).existsSync();
    final insideGit = await _gitSucceeds(parent, [
      'rev-parse',
      '--is-inside-work-tree',
    ]);
    if (!insideGit) {
      return _DormantNodeModules(
        dir: dir,
        ageDays: ageDays,
        cleanupEligible: false,
        note: 'outside git repo',
      );
    }

    final trackedRes = await _processRunner('git', [
      '-C',
      parent,
      'ls-files',
      '--',
      dir.path,
    ]);
    final hasTracked =
        trackedRes.exitCode != 0 ||
        trackedRes.stdout.toString().trim().isNotEmpty;
    if (hasTracked) {
      return _DormantNodeModules(
        dir: dir,
        ageDays: ageDays,
        cleanupEligible: false,
        note: 'contains tracked files',
      );
    }

    final isIgnored = await _gitSucceeds(parent, [
      'check-ignore',
      '-q',
      dir.path,
    ]);
    if (!isIgnored) {
      return _DormantNodeModules(
        dir: dir,
        ageDays: ageDays,
        cleanupEligible: false,
        note: 'not gitignored',
      );
    }
    if (!hasPackageJson) {
      return _DormantNodeModules(
        dir: dir,
        ageDays: ageDays,
        cleanupEligible: false,
        note: 'no sibling package.json',
      );
    }
    return _DormantNodeModules(
      dir: dir,
      ageDays: ageDays,
      cleanupEligible: true,
    );
  }

  Future<bool> _gitSucceeds(String workingDir, List<String> args) async {
    try {
      final res = await _processRunner('git', ['-C', workingDir, ...args]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

class _DormantNodeModules {
  final Directory dir;
  final int ageDays;
  final bool cleanupEligible;
  final String? note;

  const _DormantNodeModules({
    required this.dir,
    required this.ageDays,
    required this.cleanupEligible,
    this.note,
  });
}

class _EmsdkBundledNpm {
  final Directory nodeDir;
  final Directory? npmDir;
  final List<String> binShims;

  const _EmsdkBundledNpm({
    required this.nodeDir,
    required this.npmDir,
    required this.binShims,
  });
}

class _JsHygieneScan {
  final List<Directory> staleNpxDirs;
  final List<Directory> staleAubeDirs;
  final List<Link> danglingMiseNpmLinks;
  final List<_EmsdkBundledNpm> emsdkBundledNpm;
  final Directory? orphanedYarnDir;
  final List<String> laggingBundledNpm;
  final List<_DormantNodeModules> dormantRepoNodeModules;

  const _JsHygieneScan({
    required this.staleNpxDirs,
    required this.staleAubeDirs,
    required this.danglingMiseNpmLinks,
    required this.emsdkBundledNpm,
    required this.orphanedYarnDir,
    required this.laggingBundledNpm,
    required this.dormantRepoNodeModules,
  });

  bool get hasAutoCleanable =>
      staleNpxDirs.isNotEmpty ||
      staleAubeDirs.isNotEmpty ||
      danglingMiseNpmLinks.isNotEmpty ||
      emsdkBundledNpm.isNotEmpty;

  bool get hasTriage =>
      orphanedYarnDir != null ||
      laggingBundledNpm.isNotEmpty ||
      dormantRepoNodeModules.isNotEmpty;

  bool get isClean => !hasAutoCleanable && !hasTriage;

  bool get hasCleanupEligibleRepos =>
      dormantRepoNodeModules.any((d) => d.cleanupEligible);
}

List<Directory> _miseNpmToolDirs(String home) {
  final installsDir = Directory(
    p.join(home, '.local', 'share', 'mise', 'installs'),
  );
  if (!installsDir.existsSync()) return const [];
  return installsDir
      .listSync(followLinks: false)
      .whereType<Directory>()
      .where((d) => p.basename(d.path).startsWith('npm-'))
      .toList();
}

List<Directory> _findAgedSubdirs(Directory parent, DateTime cutoff) {
  if (!parent.existsSync()) return const [];
  final aged = <Directory>[];
  for (final entity in parent.listSync(followLinks: false)) {
    if (entity is! Directory) continue;
    if (entity.statSync().modified.isBefore(cutoff)) {
      aged.add(entity);
    }
  }
  aged.sort((a, b) => a.path.compareTo(b.path));
  return aged;
}

List<Directory> _filterUnreachableAubeDirs(
  List<Directory> candidates,
  List<Directory> toolDirs,
  Directory virtualStore,
) {
  if (candidates.isEmpty) return const [];
  final reachable = _reachableAubeEntries(toolDirs, virtualStore);
  if (reachable == null) return const [];
  return [
    for (final dir in candidates)
      if (!reachable.contains(p.basename(dir.path))) dir,
  ];
}

/// Computes the set of top-level entry names in [virtualStore] reachable via
/// symlinks from [toolDirs] (following transitive symlinks inside reached
/// virtual-store entries). Returns `null` if a symlink points directly at
/// [virtualStore] itself so callers skip pruning conservatively.
Set<String>? _reachableAubeEntries(
  List<Directory> toolDirs,
  Directory virtualStore,
) {
  final normalizedRoot = p.normalize(virtualStore.path);
  final roots = <String>{
    normalizedRoot,
    if (virtualStore.existsSync())
      p.normalize(virtualStore.resolveSymbolicLinksSync()),
  };

  final visited = <String>{};
  final pendingDirs = Queue<Directory>.of(toolDirs);

  while (pendingDirs.isNotEmpty) {
    final targets = _collectAubeTargetsIn(pendingDirs.removeFirst(), roots);
    if (targets == null) return null;
    for (final entry in targets) {
      if (visited.add(entry)) {
        pendingDirs.add(Directory(p.join(normalizedRoot, entry)));
      }
    }
  }

  return visited;
}

/// Collects top-level virtual-store entry names targeted by symlinks under
/// [dir]. Returns `null` if a symlink resolves to a store root itself.
Set<String>? _collectAubeTargetsIn(Directory dir, Set<String> roots) {
  if (!dir.existsSync()) return const {};
  final entries = <String>{};
  final List<FileSystemEntity> children;
  try {
    children = dir.listSync(recursive: true, followLinks: false);
  } on FileSystemException catch (e) {
    warnDiagnostic(
      'js_hygiene',
      'Failed to scan ${dir.path} for Aube links; skipping Aube pruning',
      e,
    );
    return null;
  }
  for (final entity in children) {
    if (entity is! Link) continue;
    final match = _aubeTargetMatch(entity, roots);
    if (match.pointsToRoot) return null;
    if (match.entryName case final name?) entries.add(name);
  }
  return entries;
}

({bool pointsToRoot, String? entryName}) _aubeTargetMatch(
  Link link,
  Set<String> roots,
) {
  final String target;
  try {
    target = link.targetSync();
  } on FileSystemException catch (e) {
    warnDiagnostic('js_hygiene', 'Failed to read symlink ${link.path}', e);
    return (pointsToRoot: false, entryName: null);
  }
  final resolved = p.isAbsolute(target)
      ? p.normalize(target)
      : p.normalize(p.join(link.parent.path, target));
  for (final root in roots) {
    if (p.equals(resolved, root)) {
      return (pointsToRoot: true, entryName: null);
    }
    if (p.isWithin(root, resolved)) {
      final relSegments = p.split(p.relative(resolved, from: root));
      if (relSegments.isNotEmpty && relSegments.first != '.') {
        return (pointsToRoot: false, entryName: relSegments.first);
      }
    }
  }
  return (pointsToRoot: false, entryName: null);
}

List<Link> _findDanglingMiseNpmLinks(String home) {
  final dangling = <Link>[];
  for (final toolDir in _miseNpmToolDirs(home)) {
    for (final entity in toolDir.listSync(followLinks: false)) {
      if (entity is! Link) continue;
      final target = entity.targetSync();
      final resolved = p.isAbsolute(target)
          ? target
          : p.normalize(p.join(toolDir.path, target));
      if (FileSystemEntity.typeSync(resolved) ==
          FileSystemEntityType.notFound) {
        dangling.add(entity);
      }
    }
  }
  dangling.sort((a, b) => a.path.compareTo(b.path));
  return dangling;
}

/// Returns deduplicated existing workspace root directories to scan for
/// dormant `node_modules` and `emsdk` toolchains.
///
/// Always includes `~/github`, plus any entries configured in
/// `~/.config/upkeep/js_hygiene_roots{,.corp,.local}` (one path per line;
/// relative paths and `~/` prefixes resolve against [home]).
List<Directory> _workspaceRoots(String home) {
  final found = <String, Directory>{};
  void addRoot(String rawPath) {
    final resolved = _resolveRootPath(rawPath, home);
    final dir = Directory(resolved);
    if (dir.existsSync()) {
      found.putIfAbsent(resolved, () => dir);
    }
  }

  addRoot('github');
  final upkeepDir = p.join(home, '.config', 'upkeep');
  for (final fileName in JsHygieneUpkeeper._rootsConfigFiles) {
    final file = File(p.join(upkeepDir, fileName));
    if (!file.existsSync()) continue;
    try {
      for (final raw in file.readAsLinesSync()) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        addRoot(line);
      }
    } on FileSystemException catch (e) {
      warnDiagnostic('js_hygiene', 'Failed to read ${file.path}', e);
    }
  }

  final roots = found.values.toList()..sort((a, b) => a.path.compareTo(b.path));
  return roots;
}

String _resolveRootPath(String rawPath, String home) {
  if (rawPath == '~') return p.normalize(home);
  if (rawPath.startsWith('~/')) {
    return p.normalize(p.join(home, rawPath.substring(2)));
  }
  return p.isAbsolute(rawPath)
      ? p.normalize(rawPath)
      : p.normalize(p.join(home, rawPath));
}

/// Locates Emscripten SDK (`emsdk`) directories containing a `node/` tree
/// under configured workspace roots without walking deep `third_party` or
/// `dart-sdk` trees.
List<Directory> _findEmsdkDirs(String home) {
  final roots = _workspaceRoots(home);
  if (roots.isEmpty) return const [];

  final found = <String, Directory>{};
  void addCandidate(String emsdkPath) {
    if (Directory(p.join(emsdkPath, 'node')).existsSync()) {
      final normalized = p.normalize(emsdkPath);
      found.putIfAbsent(normalized, () => Directory(normalized));
    }
  }

  for (final child in roots.expand(_listChildDirs)) {
    final name = p.basename(child.path);
    if (name == 'emsdk') {
      addCandidate(child.path);
    } else if (name == 'dart-sdk') {
      _collectDartSdkEmsdkDirs(child, addCandidate);
    } else {
      addCandidate(p.join(child.path, 'third_party', 'emsdk'));
      addCandidate(p.join(child.path, 'sdk', 'third_party', 'emsdk'));
    }
  }

  final result = found.values.toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return result;
}

void _collectDartSdkEmsdkDirs(
  Directory dartSdkRoot,
  void Function(String) addCandidate,
) {
  for (final level1 in _listChildDirs(dartSdkRoot)) {
    addCandidate(p.join(level1.path, 'sdk', 'third_party', 'emsdk'));
    for (final level2 in _listChildDirs(level1)) {
      addCandidate(p.join(level2.path, 'sdk', 'third_party', 'emsdk'));
    }
  }
}

List<Directory> _listChildDirs(Directory dir) {
  final List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } on FileSystemException {
    return const [];
  }
  return [
    for (final entity in entries)
      if (entity is Directory && !p.basename(entity.path).startsWith('.'))
        entity,
  ];
}

/// Finds bundled `npm` directories and `bin/{npm,npx}` shims inside `emsdk`
/// Node toolchains. Emscripten (`emcc`) only invokes `bin/node`, so stripping
/// bundled `npm` removes outdated transitive packages without affecting builds.
List<_EmsdkBundledNpm> _findEmsdkBundledNpm(String home) {
  final nodeVerDirs = _findEmsdkDirs(home).expand(
    (emsdkDir) => _listChildDirs(Directory(p.join(emsdkDir.path, 'node'))),
  );
  final found = <_EmsdkBundledNpm>[];
  for (final nodeVerDir in nodeVerDirs) {
    final npmPath = p.join(nodeVerDir.path, 'lib', 'node_modules', 'npm');
    final hasNpmDir =
        FileSystemEntity.typeSync(npmPath, followLinks: false) ==
        FileSystemEntityType.directory;
    final binShims = [
      for (final shim in const ['npm', 'npx'])
        if (FileSystemEntity.typeSync(
              p.join(nodeVerDir.path, 'bin', shim),
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound)
          p.join(nodeVerDir.path, 'bin', shim),
    ];
    if (hasNpmDir || binShims.isNotEmpty) {
      found.add(
        _EmsdkBundledNpm(
          nodeDir: nodeVerDir,
          npmDir: hasNpmDir ? Directory(npmPath) : null,
          binShims: binShims,
        ),
      );
    }
  }
  found.sort((a, b) => a.nodeDir.path.compareTo(b.nodeDir.path));
  return found;
}

List<String> _findLaggingBundledNpm(String home) {
  final nodeInstallsDir = Directory(
    p.join(home, '.local', 'share', 'mise', 'installs', 'node'),
  );
  if (!nodeInstallsDir.existsSync()) return const [];

  final lagging = <String>[];
  final entries = nodeInstallsDir.listSync(followLinks: false)
    ..sort((a, b) => a.path.compareTo(b.path));

  for (final entity in entries) {
    if (entity is! Directory) continue;
    final npmPkg = File(
      p.join(entity.path, 'lib', 'node_modules', 'npm', 'package.json'),
    );
    if (!npmPkg.existsSync()) continue;
    final version = _readPackageVersion(npmPkg);
    if (version == null) continue;
    final major = int.tryParse(version.split('.').first);
    if (major != null && major < JsHygieneUpkeeper._minBundledNpmMajor) {
      lagging.add(
        'Node ${p.basename(entity.path)} bundles npm $version '
        '(< ${JsHygieneUpkeeper._minBundledNpmMajor}; drop unused Node major '
        'from ~/.config/mise/config.toml)',
      );
    }
  }
  return lagging;
}

String? _readPackageVersion(File packageJson) {
  try {
    final decoded = jsonDecode(packageJson.readAsStringSync());
    if (decoded is Map<String, dynamic>) {
      final version = decoded['version'];
      if (version is String && version.isNotEmpty) return version;
    }
  } catch (_) {}
  return null;
}

void _collectNodeModulesDirs(Directory dir, int depth, List<Directory> found) {
  if (depth > JsHygieneUpkeeper._maxRepoScanDepth) return;
  List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } catch (_) {
    return;
  }
  for (final entity in entries) {
    if (entity is! Directory) continue;
    final name = p.basename(entity.path);
    if (name == 'node_modules') {
      found.add(entity);
      continue;
    }
    if (name.startsWith('.') ||
        JsHygieneUpkeeper._prunedDirNames.contains(name)) {
      continue;
    }
    _collectNodeModulesDirs(entity, depth + 1, found);
  }
}

({List<String> removedParts, List<String> failures}) _executeCleanup(
  _JsHygieneScan scan, {
  required bool cleanup,
}) {
  final failures = <String>[];
  final npxRemoved = _deleteDirs(scan.staleNpxDirs, failures);
  final aubeRemoved = _deleteDirs(scan.staleAubeDirs, failures);
  final linksRemoved = _deleteDanglingMiseLinks(
    scan.danglingMiseNpmLinks,
    failures,
  );
  final emsdkRemoved = _stripEmsdkBundledNpm(scan.emsdkBundledNpm, failures);
  final dormantRemoved = cleanup
      ? _deleteDirs([
          for (final d in scan.dormantRepoNodeModules)
            if (d.cleanupEligible) d.dir,
        ], failures)
      : 0;

  return (
    removedParts: [
      if (npxRemoved > 0) '$npxRemoved stale _npx cache(s)',
      if (aubeRemoved > 0)
        '$aubeRemoved stale aube virtual-store entry/entries',
      if (linksRemoved > 0) '$linksRemoved dangling mise npm symlink(s)',
      if (emsdkRemoved > 0) '$emsdkRemoved emsdk bundled npm install(s)',
      if (dormantRemoved > 0) '$dormantRemoved dormant repo node_modules',
    ],
    failures: failures,
  );
}

int _stripEmsdkBundledNpm(
  List<_EmsdkBundledNpm> installs,
  List<String> failures,
) {
  var removed = 0;
  for (final install in installs) {
    final beforeFailures = failures.length;
    if (install.npmDir case final npmDir? when npmDir.existsSync()) {
      _deleteEntity(npmDir, failures, recursive: true);
    }
    for (final shimPath in install.binShims) {
      final entity = switch (FileSystemEntity.typeSync(
        shimPath,
        followLinks: false,
      )) {
        FileSystemEntityType.link => Link(shimPath),
        FileSystemEntityType.file => File(shimPath),
        _ => null,
      };
      if (entity != null) _deleteEntity(entity, failures);
    }
    if (failures.length == beforeFailures) removed++;
  }
  return removed;
}

bool _deleteEntity(
  FileSystemEntity entity,
  List<String> failures, {
  bool recursive = false,
}) {
  try {
    entity.deleteSync(recursive: recursive);
    return true;
  } on FileSystemException catch (e) {
    failures.add('${entity.path}: ${e.message}');
    return false;
  }
}

int _deleteDirs(List<Directory> dirs, List<String> failures) {
  var removed = 0;
  for (final dir in dirs) {
    if (!dir.existsSync()) continue;
    if (_deleteEntity(dir, failures, recursive: true)) removed++;
  }
  return removed;
}

int _deleteDanglingMiseLinks(List<Link> links, List<String> failures) {
  var removed = 0;
  final touchedParents = <Directory>{};
  for (final link in links) {
    try {
      if (FileSystemEntity.typeSync(link.path, followLinks: false) ==
          FileSystemEntityType.link) {
        link.deleteSync();
        removed++;
        touchedParents.add(link.parent);
      }
    } on FileSystemException catch (e) {
      failures.add('${link.path}: ${e.message}');
    }
  }
  for (final parent in touchedParents) {
    try {
      if (parent.existsSync() && parent.listSync(followLinks: false).isEmpty) {
        parent.deleteSync();
      }
    } on FileSystemException catch (e) {
      failures.add('${parent.path}: ${e.message}');
    }
  }
  return removed;
}

int _remainingTriageCount(_JsHygieneScan scan, {required bool cleanedDormant}) {
  var count = 0;
  if (scan.orphanedYarnDir != null) count++;
  count += scan.laggingBundledNpm.length;
  for (final d in scan.dormantRepoNodeModules) {
    if (!cleanedDormant || !d.cleanupEligible) count++;
  }
  return count;
}

String _buildSummary(_JsHygieneScan scan) {
  final parts = <String>[
    if (scan.staleNpxDirs.isNotEmpty)
      '${scan.staleNpxDirs.length} stale _npx cache(s)',
    if (scan.staleAubeDirs.isNotEmpty)
      '${scan.staleAubeDirs.length} stale aube store entry/entries',
    if (scan.danglingMiseNpmLinks.isNotEmpty)
      '${scan.danglingMiseNpmLinks.length} dangling mise npm symlink(s)',
    if (scan.emsdkBundledNpm.isNotEmpty)
      '${scan.emsdkBundledNpm.length} emsdk bundled npm install(s)',
    if (scan.orphanedYarnDir != null) 'orphaned ~/.yarn cache',
    if (scan.laggingBundledNpm.isNotEmpty)
      '${scan.laggingBundledNpm.length} Node install(s) with old npm',
    if (scan.dormantRepoNodeModules.isNotEmpty)
      '${scan.dormantRepoNodeModules.length} dormant repo node_modules',
  ];
  return parts.join(', ');
}

List<String> _buildDetails(_JsHygieneScan scan, String home) => [
  if (scan.staleNpxDirs.isNotEmpty) ...[
    'Stale ~/.npm/_npx caches (auto-removed by "upkeep update js_hygiene"):',
    ...scan.staleNpxDirs.map((d) => '  ${p.basename(d.path)}'),
  ],
  if (scan.staleAubeDirs.isNotEmpty)
    'Stale ~/.cache/aube/virtual-store entries: '
        '${scan.staleAubeDirs.length} package(s) '
        '(auto-removed by "upkeep update js_hygiene")',
  if (scan.danglingMiseNpmLinks.isNotEmpty) ...[
    'Dangling mise npm symlinks (auto-removed by "upkeep update js_hygiene"):',
    ...scan.danglingMiseNpmLinks.map(
      (l) => '  ${_abbreviateHome(l.path, home)}',
    ),
  ],
  if (scan.emsdkBundledNpm.isNotEmpty) ...[
    'emsdk bundled npm installs (auto-removed by "upkeep update js_hygiene"):',
    ...scan.emsdkBundledNpm.map(
      (e) => '  ${_abbreviateHome(e.nodeDir.path, home)}',
    ),
  ],
  if (scan.orphanedYarnDir != null)
    'Orphaned ~/.yarn cache found with no yarn binary on PATH '
        '(remove with "rm -rf ~/.yarn")',
  if (scan.laggingBundledNpm.isNotEmpty) ...[
    'Bundled npm version lag:',
    ...scan.laggingBundledNpm.map((item) => '  $item'),
  ],
  if (scan.dormantRepoNodeModules.isNotEmpty) ...[
    'Dormant repo node_modules:',
    ...scan.dormantRepoNodeModules.map((d) => _formatDormantEntry(d, home)),
  ],
];

String _formatDormantEntry(_DormantNodeModules d, String home) {
  final suffix = d.note != null
      ? ' (${d.ageDays}d old; ${d.note})'
      : ' (${d.ageDays}d old; gitignored, cleanable via --cleanup)';
  return '  ${_abbreviateHome(d.dir.path, home)}$suffix';
}

String? _buildActionHint(_JsHygieneScan scan) {
  final hints = <String>[];
  if (scan.hasCleanupEligibleRepos) {
    hints.add('upkeep update js_hygiene --cleanup');
  }
  if (scan.orphanedYarnDir != null) {
    hints.add('rm -rf ~/.yarn');
  }
  if (scan.laggingBundledNpm.isNotEmpty) {
    hints.add('audit ~/.config/mise/config.toml');
  }
  return hints.isEmpty ? null : hints.join(' / ');
}

String _abbreviateHome(String path, String home) {
  if (p.isWithin(home, path)) {
    return '~/${p.relative(path, from: home)}';
  }
  return path;
}
