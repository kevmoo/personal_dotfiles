import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:pubspec_parse/pubspec_parse.dart';

class AuditCommand extends Command<int> {
  @override
  final String name = 'audit';

  @override
  final String description =
      'Audit the sync and branch status of local git repositories.';

  AuditCommand() {
    argParser
      ..addFlag(
        'sync',
        abbr: 's',
        negatable: false,
        help: 'Pull tracking branch if behind (fast-forward only)',
      )
      ..addFlag(
        'write',
        abbr: 'w',
        negatable: false,
        help: 'Write results table back to target directory README.md',
      );
  }

  @override
  Future<int> run() async {
    final sync = argResults!['sync'] as bool;
    final writeReadme = argResults!['write'] as bool;
    final positional = argResults!.rest;

    final targetPath = positional.isNotEmpty
        ? positional.first
        : '${Platform.environment['HOME']}/github/kevmoo';

    final targetDir = Directory(targetPath);
    if (!targetDir.existsSync()) {
      stderr.writeln('Target directory not found: $targetPath');
      return 1;
    }

    final rows = await _collectRows(targetDir, sync: sync);
    final output = _renderReport(rows, targetPath: targetPath);
    print(output);

    if (writeReadme) {
      File('$targetPath/README.md').writeAsStringSync(output);
      stderr.writeln('Updated $targetPath/README.md');
    }
    return 0;
  }
}

/// Scans [targetDir] and produces one row per repository, sorted for display.
///
/// Git-backed directories are audited in parallel; plain directories are
/// reported as local scratch space.
Future<List<Map<String, String>>> _collectRows(
  Directory targetDir, {
  required bool sync,
}) async {
  final entities = targetDir.listSync().whereType<Directory>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  final rows = <Map<String, String>>[];
  final futures = <Future<void>>[];

  for (final dir in entities) {
    final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (name.startsWith('.') || name.startsWith('_')) continue;

    final sdkConstraint = _sdkConstraint(dir);

    final gitType = FileSystemEntity.typeSync('${dir.path}/.git');
    if (gitType == FileSystemEntityType.notFound) {
      rows.add({
        'name': name,
        'path': dir.path,
        'remote': 'None',
        'sdk': sdkConstraint,
        'date': 'N/A',
        'status': '⚪ Local scratch (No .git repo)',
      });
      continue;
    }

    futures.add(
      _auditRepo(
        dir,
        name: name,
        sdkConstraint: sdkConstraint,
        sync: sync,
      ).then(rows.add),
    );
  }

  await Future.wait(futures);
  rows.sort(_compareRows);
  return rows;
}

/// Extracts the `environment: sdk:` constraint from a directory's
/// `pubspec.yaml`, or `'-'` when absent or unreadable.
String _sdkConstraint(Directory dir) {
  final pubspecFile = File('${dir.path}/pubspec.yaml');
  if (!pubspecFile.existsSync()) return '-';
  try {
    final pubspec = Pubspec.parse(
      pubspecFile.readAsStringSync(),
      lenient: true,
    );
    return pubspec.environment['sdk']?.toString() ?? '-';
  } catch (_) {
    return '-';
  }
}

/// Gathers the full status row for one git repository.
Future<Map<String, String>> _auditRepo(
  Directory dir, {
  required String name,
  required String sdkConstraint,
  required bool sync,
}) async {
  await Process.run('git', ['fetch'], workingDirectory: dir.path);

  final remote =
      await _gitOrNull(dir.path, ['remote', 'get-url', 'origin']) ?? 'None';
  final branch = await _currentBranch(dir.path);
  final statusOut = await _gitStdout(dir.path, ['status', '--porcelain', '-u']);
  final dirtyCount = statusOut.split('\n').where((l) => l.isNotEmpty).length;
  final defBranch = await _defaultBranch(dir.path);
  final (:ahead, :behind) = await _aheadBehind(dir.path, defBranch);
  final lastDate = await _lastHumanCommitDate(dir.path);

  String statusStr;
  if (dirtyCount > 0) {
    statusStr = '🔴 Dirty ($dirtyCount uncommitted on $branch)';
    if (behind > 0) statusStr += ', Behind by $behind';
  } else if (branch != defBranch) {
    statusStr = '🟡 Branch: $branch';
    if (ahead > 0) statusStr += ' (Ahead by $ahead)';
    if (behind > 0) statusStr += ' (Behind by $behind)';
  } else if (ahead > 0) {
    statusStr = '🟡 Ahead by $ahead on $branch';
  } else if (behind > 0) {
    final synced =
        sync &&
        (await Process.run('git', [
              'pull',
              '--ff-only',
            ], workingDirectory: dir.path)).exitCode ==
            0;
    statusStr = synced
        ? '🟢 Synced (+$behind commits to $branch)'
        : '⏳ Behind by $behind on $branch';
  } else {
    statusStr = '🟢 Clean (Up-to-date on $branch)';
  }

  return {
    'name': name,
    'path': dir.path,
    'remote': remote,
    'sdk': sdkConstraint,
    'date': lastDate,
    'status': statusStr,
  };
}

/// The current branch name, falling back to `HEAD` when detached or unset.
Future<String> _currentBranch(String repoPath) async {
  var branch = await _gitStdout(repoPath, ['branch', '--show-current']);
  if (branch.isEmpty) {
    branch = await _gitStdout(repoPath, ['rev-parse', '--abbrev-ref', 'HEAD']);
    if (branch.isEmpty) branch = 'HEAD';
  }
  return branch;
}

/// Runs git and returns trimmed stdout, or `null` on a non-zero exit.
Future<String?> _gitOrNull(String repoPath, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: repoPath);
  return result.exitCode == 0 ? result.stdout.toString().trim() : null;
}

/// Runs git and returns trimmed stdout regardless of exit code.
Future<String> _gitStdout(String repoPath, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: repoPath);
  return result.stdout.toString().trim();
}

/// The remote default branch, falling back to `main` when unset.
Future<String> _defaultBranch(String repoPath) async {
  final symbolicRef = await _gitOrNull(repoPath, [
    'symbolic-ref',
    'refs/remotes/origin/HEAD',
  ]);
  return symbolicRef?.replaceAll('refs/remotes/origin/', '') ?? 'main';
}

/// Commits ahead of / behind `origin/[defBranch]`; zeros when unknown.
Future<({int ahead, int behind})> _aheadBehind(
  String repoPath,
  String defBranch,
) async {
  final counts = await _gitOrNull(repoPath, [
    'rev-list',
    '--left-right',
    '--count',
    'HEAD...origin/$defBranch',
  ]);
  final parts = counts?.split(RegExp(r'\s+'));
  if (parts == null || parts.length != 2) return (ahead: 0, behind: 0);
  return (
    ahead: int.tryParse(parts[0]) ?? 0,
    behind: int.tryParse(parts[1]) ?? 0,
  );
}

/// Date of the most recent commit not authored by dependabot, or `'N/A'`.
Future<String> _lastHumanCommitDate(String repoPath) async {
  final log = await _gitStdout(repoPath, [
    'log',
    '-n',
    '20',
    '--format=%ad|%an|%s',
    '--date=short',
  ]);
  for (final line in log.split('\n')) {
    final parts = line.split('|');
    if (parts.length >= 3 && !parts[1].toLowerCase().contains('dependabot')) {
      return parts[0];
    }
  }
  return 'N/A';
}

/// Sort key: dirty/behind first, then branches, then clean, then scratch;
/// ties broken by date descending.
int _compareRows(Map<String, String> a, Map<String, String> b) {
  final pA = _statusPriority(a['status']!);
  final pB = _statusPriority(b['status']!);
  if (pA != pB) return pA.compareTo(pB);
  return b['date']!.compareTo(a['date']!);
}

int _statusPriority(String status) {
  if (status.startsWith('🔴')) return 0;
  if (status.startsWith('⏳')) return 1;
  if (status.startsWith('🟡')) return 2;
  if (status.startsWith('🟢')) return 3;
  return 4;
}

/// Renders the audit rows as the markdown workspace report.
String _renderReport(
  List<Map<String, String>> rows, {
  required String targetPath,
}) {
  final buffer = StringBuffer()
    ..writeln('# kevmoo Repositories & Workspace Layout')
    ..writeln()
    ..writeln('## Overview')
    ..writeln()
    ..writeln(
      '* **Scope**: Public repositories under [github.com/kevmoo](https://github.com/kevmoo) containing Dart code, alongside local development workspaces.',
    )
    ..writeln(
      '* **Workspace Organization**: Personal repositories are consolidated under [~/github/kevmoo](file://$targetPath).',
    )
    ..writeln()
    ..writeln('---')
    ..writeln()
    ..writeln('## Locally Synced Repositories')
    ..writeln()
    ..writeln(
      '| Local Directory | Remote Repository | SDK Constraint | Last Human Commit | Local Sync & Branch Status |',
    )
    ..writeln('| :--- | :--- | :--- | :--- | :--- |');

  for (final r in rows) {
    final name = r['name']!;
    final locLink = '[$name](file://${r['path']!})';
    final remLink = formatRemoteLink(r['remote']!, name);
    buffer.writeln(
      '| $locLink | $remLink | ${r['sdk']!} | ${r['date']!} | ${r['status']!} |',
    );
  }
  buffer.writeln();

  return buffer.toString();
}

/// Markdown link for the remote column; `'None'` passes through.
@visibleForTesting
String formatRemoteLink(String remote, String name) {
  if (remote == 'None') return 'None';
  var cleanUrl = remote.replaceAll('git@github.com:', 'https://github.com/');
  if (cleanUrl.endsWith('.git')) {
    cleanUrl = cleanUrl.substring(0, cleanUrl.length - 4);
  }
  final uri = Uri.tryParse(cleanUrl);
  final segments = uri != null && uri.host.isNotEmpty
      ? uri.pathSegments.where((s) => s.isNotEmpty).toList()
      : const <String>[];
  final label = segments.length >= 2
      ? '${segments[segments.length - 2]}/${segments.last}'
      : name;
  return '[$label]($cleanUrl)';
}
