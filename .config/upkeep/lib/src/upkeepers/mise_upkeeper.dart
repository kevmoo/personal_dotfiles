import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class MiseUpkeeper implements Upkeeper {
  final ProcessRunner? _customRunner;

  MiseUpkeeper({ProcessRunner? processRunner}) : _customRunner = processRunner;

  Future<ProcessResult> _run(String executable, List<String> arguments) =>
      _customRunner != null
      ? _customRunner(executable, arguments)
      : defaultProcessRunner(executable, arguments);

  @override
  String get id => 'mise';

  @override
  String get displayName => 'Mise Tool Versions';

  @override
  Future<bool> isSupported() async {
    try {
      final result = await _run('which', ['mise']);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<UpkeepStatus> check() async {
    try {
      final results = await Future.wait([
        _run('mise', ['outdated', '--json']),
        _run('mise', ['ls', '--prunable', '--json']),
        _run('mise', ['audit', '--json']),
      ]);

      final outdatedResult = results[0];
      if (outdatedResult.exitCode != 0) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: 'Failed to check mise status',
          errorMessage: outdatedResult.stderr.toString().trim(),
        );
      }

      final outdatedTools = _parseOutdated(
        outdatedResult.stdout.toString().trim(),
      );
      final prunableResult = results[1];
      final prunableTools = prunableResult.exitCode == 0
          ? _parsePrunable(prunableResult.stdout.toString().trim())
          : const <String>[];
      final auditResult = results[2];
      final vulnerabilities =
          (auditResult.exitCode == 0 || auditResult.exitCode == 1)
          ? _parseAudit(auditResult.stdout.toString().trim())
          : const <String>[];

      if (outdatedTools.isEmpty &&
          prunableTools.isEmpty &&
          vulnerabilities.isEmpty) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.upToDate,
          summary: 'All tool versions current',
        );
      }

      final summaryParts = <String>[
        if (outdatedTools.isNotEmpty)
          '${outdatedTools.length} tool version(s) outdated',
        if (prunableTools.isNotEmpty) '${prunableTools.length} prunable',
        if (vulnerabilities.isNotEmpty) '${vulnerabilities.length} vulnerable',
      ];
      final hasAutoFix = outdatedTools.isNotEmpty || prunableTools.isNotEmpty;

      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: hasAutoFix ? UpkeepState.outdated : UpkeepState.needsTriage,
        summary: summaryParts.join(', '),
        details: [...outdatedTools, ...prunableTools, ...vulnerabilities],
        actionHint: vulnerabilities.isNotEmpty
            ? 'Bump pinned version in ~/.config/mise/config.toml or run "mise audit"'
            : null,
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception during mise check',
        errorMessage: e.toString(),
      );
    }
  }

  Future<({int exitCode, String stderr})> _runMiseStep(
    List<String> args, {
    required bool verbose,
  }) async {
    if (verbose && _customRunner == null) {
      final process = await Process.start(
        'mise',
        args,
        mode: ProcessStartMode.inheritStdio,
      );
      return (exitCode: await process.exitCode, stderr: '');
    }
    final res = await _run('mise', args);
    return (exitCode: res.exitCode, stderr: res.stderr.toString().trim());
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    try {
      final upgrade = await _runMiseStep(['upgrade'], verbose: verbose);
      if (upgrade.exitCode != 0) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'mise upgrade exited with code ${upgrade.exitCode}',
          errorMessage: upgrade.stderr.isEmpty ? null : upgrade.stderr,
        );
      }

      final prune = await _runMiseStep(['prune', '-y'], verbose: verbose);
      if (prune.exitCode != 0) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message:
              'Upgraded mise tools, but mise prune -y exited with code '
              '${prune.exitCode}',
          errorMessage: prune.stderr.isEmpty ? null : prune.stderr,
        );
      }

      final cachePrune = await _runMiseStep([
        'cache',
        'prune',
      ], verbose: verbose);
      final cacheNote = cachePrune.exitCode == 0
          ? ', and pruned cache'
          : ' (mise cache prune exited with code ${cachePrune.exitCode})';

      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: true,
        message: 'Upgraded mise tools, pruned unused versions$cacheNote',
      );
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Failed to run mise upgrade',
        errorMessage: e.toString(),
      );
    }
  }
}

List<String> _parseOutdated(String output) {
  if (output.isEmpty || output == '{}' || output == '[]') return const [];
  final dynamic parsed = jsonDecode(output);
  final details = <String>[];

  if (parsed is Map<String, dynamic>) {
    parsed.forEach((tool, info) {
      if (info is Map<String, dynamic>) {
        final current = info['current'] ?? info['requested'] ?? 'unknown';
        final latest = info['latest'] ?? 'latest';
        details.add('$tool ($current -> $latest)');
      }
    });
  } else if (parsed is List) {
    for (final item in parsed.whereType<Map<String, dynamic>>()) {
      final name = item['name'] ?? item['plugin'] ?? 'unknown';
      final current = item['current'] ?? 'unknown';
      final latest = item['latest'] ?? 'latest';
      details.add('$name ($current -> $latest)');
    }
  }
  return details;
}

List<String> _parsePrunable(String output) {
  if (output.isEmpty || output == '{}' || output == '[]') return const [];
  try {
    final dynamic parsed = jsonDecode(output);
    if (parsed is! Map<String, dynamic>) return const [];
    final details = <String>[];
    for (final MapEntry(key: tool, value: entries) in parsed.entries) {
      if (entries is! List) continue;
      for (final entry in entries.whereType<Map<String, dynamic>>()) {
        final version = entry['version'] ?? 'unknown';
        details.add('Prunable: $tool@$version');
      }
    }
    return details;
  } on FormatException catch (e) {
    warnDiagnostic('mise', 'Failed to parse mise ls --prunable JSON', e);
    return const [];
  }
}

List<String> _parseAudit(String output) {
  if (output.isEmpty) return const [];
  try {
    final dynamic parsed = jsonDecode(output);
    if (parsed is! Map<String, dynamic>) return const [];
    final vulns = parsed['vulnerabilities'];
    if (vulns is! List || vulns.isEmpty) return const [];

    final counts = <String, int>{};
    final fixedByTool = <String, Set<String>>{};
    for (final item in vulns.whereType<Map<String, dynamic>>()) {
      final rawFixed = item['fixed'];
      final fixedVersions = rawFixed is List
          ? rawFixed
                .map((f) => f.toString())
                .where((s) => s.isNotEmpty)
                .toList()
          : const <String>[];
      // Skip advisories with no fixed version (e.g. unpatched upstream
      // advisories) so tools already on latest do not stick in needsTriage.
      if (fixedVersions.isEmpty) continue;
      final tool = item['tool']?.toString() ?? 'unknown';
      final version = item['version']?.toString() ?? 'unknown';
      final key = '$tool@$version';
      counts[key] = (counts[key] ?? 0) + 1;
      (fixedByTool[key] ??= <String>{}).addAll(fixedVersions);
    }

    return [
      for (final MapEntry(key: toolKey, value: count) in counts.entries)
        _formatAuditEntry(toolKey, count, fixedByTool[toolKey]!),
    ];
  } on FormatException catch (e) {
    warnDiagnostic('mise', 'Failed to parse mise ls --prunable JSON', e);
    return const [];
  }
}

String _formatAuditEntry(String toolKey, int count, Set<String> fixed) {
  final label = count == 1 ? '1 advisory' : '$count advisories';
  final sortedFixed = fixed.toList()..sort();
  return 'Vulnerable: $toolKey ($label; fixed in ${sortedFixed.join(', ')})';
}
