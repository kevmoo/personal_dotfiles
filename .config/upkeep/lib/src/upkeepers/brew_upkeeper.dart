import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class BrewUpkeeper implements Upkeeper {
  final bool? isCloudtopOverride;
  final String Function()? homeDirOverride;
  final String Function()? brewPrefixOverride;
  final ProcessRunner _processRunner;

  BrewUpkeeper({
    this.isCloudtopOverride,
    this.homeDirOverride,
    this.brewPrefixOverride,
    ProcessRunner? processRunner,
  }) : _processRunner = processRunner ?? defaultProcessRunner;

  @override
  String get id => 'brew';

  @override
  String get displayName => 'Homebrew Package Upgrades';

  bool _isCloudtop() {
    if (isCloudtopOverride != null) return isCloudtopOverride!;
    return Platform.isLinux &&
        (Directory('/google/src').existsSync() ||
            File('/etc/glinux-release').existsSync());
  }

  @override
  Future<bool> isSupported() async {
    if (_isCloudtop()) return false;
    try {
      final result = await _processRunner('which', ['brew']);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  String _homeDir() => homeDirOverride != null
      ? homeDirOverride!()
      : (Platform.environment['HOME'] ?? Directory.current.path);

  String _getOsBrewfilePath() {
    final home = _homeDir();
    if (Platform.isMacOS) {
      return p.join(home, '.config', 'brew', 'Brewfile.mac');
    } else {
      return p.join(home, '.config', 'brew', 'Brewfile.linux');
    }
  }

  Set<String> _parseBrewfileEntries(String filePath, String prefix) {
    final file = File(filePath);
    if (!file.existsSync()) return {};
    final lines = file.readAsLinesSync();
    final set = <String>{};
    final regExp = RegExp('^${RegExp.escape(prefix)}\\s+"([^"]+)"');
    for (final line in lines) {
      final match = regExp.firstMatch(line.trim());
      if (match != null) {
        set.add(match.group(1)!);
      }
    }
    return set;
  }

  bool _isDirectlyInBrewfile(String name, Set<String> expected) {
    if (expected.contains(name)) return true;
    for (final exp in expected) {
      if (exp == name || exp.endsWith('/$name') || name.endsWith('/$exp')) {
        return true;
      }
    }
    return false;
  }

  ({List<String> direct, List<String> dependency}) _partitionOutdatedItems(
    List<dynamic> items,
    Set<String> expected, {
    required String kind,
  }) {
    final direct = <String>[];
    final dependency = <String>[];
    for (final raw in items.whereType<Map<String, dynamic>>()) {
      final name = (raw['name'] as String?) ?? 'unknown';
      final installedList = raw['installed_versions'] as List?;
      final current =
          installedList?.firstOrNull ?? raw['installed_version'] ?? 'curr';
      final latest = raw['current_version'] ?? 'latest';
      if (_isDirectlyInBrewfile(name, expected)) {
        direct.add('Outdated Brewfile $kind: $name ($current -> $latest)');
      } else {
        dependency.add(
          'Outdated dependency $kind: $name ($current -> $latest)',
        );
      }
    }
    return (direct: direct, dependency: dependency);
  }

  @override
  Future<UpkeepStatus> check() async {
    try {
      final home = _homeDir();
      final sharedBrewfile = p.join(home, '.config', 'brew', 'Brewfile.shared');
      final osBrewfile = _getOsBrewfilePath();

      final expectedFormulae = {
        ..._parseBrewfileEntries(sharedBrewfile, 'brew'),
        ..._parseBrewfileEntries(osBrewfile, 'brew'),
      };
      final expectedCasks = {
        ..._parseBrewfileEntries(sharedBrewfile, 'cask'),
        ..._parseBrewfileEntries(osBrewfile, 'cask'),
      };

      final (outdatedResult, prunableFormulae) = await (
        _processRunner('brew', ['outdated', '--json']),
        _checkAutoremovableFormulae(),
      ).wait;
      final rawOut = outdatedResult.stdout.toString().trim();
      if (outdatedResult.exitCode != 0) {
        final errOut = outdatedResult.stderr.toString().trim();
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary:
              'brew outdated --json failed (exit ${outdatedResult.exitCode})',
          errorMessage: errOut.isNotEmpty
              ? errOut
              : (rawOut.isNotEmpty ? rawOut : null),
        );
      }

      final directOutdatedDetails = <String>[];
      final dependencyOutdatedDetails = <String>[];

      if (rawOut.isNotEmpty) {
        try {
          final dynamic parsed = jsonDecode(rawOut);
          if (parsed is Map<String, dynamic>) {
            final formulae = _partitionOutdatedItems(
              parsed['formulae'] as List? ?? const [],
              expectedFormulae,
              kind: 'formula',
            );
            final casks = _partitionOutdatedItems(
              parsed['casks'] as List? ?? const [],
              expectedCasks,
              kind: 'cask',
            );
            directOutdatedDetails
              ..addAll(formulae.direct)
              ..addAll(casks.direct);
            dependencyOutdatedDetails
              ..addAll(formulae.dependency)
              ..addAll(casks.dependency);
          }
        } on FormatException catch (e) {
          warnDiagnostic(id, 'Failed to parse brew outdated JSON', e);
        }
      }

      final orphanNodeModules = await _checkOrphanedNodeModules();
      final prunableDetails = [
        for (final f in prunableFormulae) 'Prunable formula: $f',
      ];
      final details = <String>[
        ...directOutdatedDetails,
        ...dependencyOutdatedDetails,
        ...prunableDetails,
        if (orphanNodeModules != null) ...[
          'Orphaned Homebrew node_modules (${orphanNodeModules.entries.length} '
              'entry/entries in ${orphanNodeModules.dirPath}; no Homebrew node formula installed):',
          ...orphanNodeModules.entries.map((e) => '  $e'),
        ],
      ];
      if (details.isEmpty) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.upToDate,
          summary: 'All installed Homebrew packages & casks up to date',
        );
      }

      final hasAutoFix =
          directOutdatedDetails.isNotEmpty ||
          dependencyOutdatedDetails.isNotEmpty ||
          prunableDetails.isNotEmpty;
      final summaryParts = <String>[
        if (directOutdatedDetails.isNotEmpty)
          '${directOutdatedDetails.length} Brewfile outdated',
        if (dependencyOutdatedDetails.isNotEmpty)
          '${dependencyOutdatedDetails.length} dependencies outdated',
        if (prunableDetails.isNotEmpty) '${prunableDetails.length} prunable',
        if (orphanNodeModules != null)
          'orphaned lib/node_modules (${orphanNodeModules.entries.length})',
      ];

      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: hasAutoFix ? UpkeepState.outdated : UpkeepState.needsTriage,
        summary: summaryParts.join(', '),
        details: details,
        actionHint: orphanNodeModules != null
            ? 'Remove orphaned ${orphanNodeModules.dirPath}'
            : null,
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception during brew audit',
        errorMessage: e.toString(),
      );
    }
  }

  Future<List<String>> _checkAutoremovableFormulae() async {
    final res = await _processRunner('brew', ['autoremove', '--dry-run']);
    if (res.exitCode != 0) {
      final errOut = res.stderr.toString().trim();
      warnDiagnostic(
        id,
        'brew autoremove --dry-run failed (exit ${res.exitCode})',
        errOut.isNotEmpty ? errOut : null,
      );
      return const [];
    }
    return res.stdout
        .toString()
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('==>'))
        .toList();
  }

  Future<({String dirPath, List<String> entries})?>
  _checkOrphanedNodeModules() async {
    final prefix = await _resolveBrewPrefix();
    if (prefix == null || prefix.isEmpty) return null;

    final nodeModulesDir = Directory(p.join(prefix, 'lib', 'node_modules'));
    if (!nodeModulesDir.existsSync()) return null;

    final entries =
        nodeModulesDir
            .listSync(followLinks: false)
            .map((e) => p.basename(e.path))
            .where((name) => name != '.DS_Store')
            .toList()
          ..sort();
    if (entries.isEmpty) return null;

    final formulaeRes = await _processRunner('brew', ['list', '--formula']);
    if (formulaeRes.exitCode != 0) return null;

    final hasBrewNode = formulaeRes.stdout
        .toString()
        .split('\n')
        .map((l) => l.trim())
        .any((name) => name == 'node' || name.startsWith('node@'));
    if (hasBrewNode) return null;

    return (dirPath: nodeModulesDir.path, entries: entries);
  }

  Future<String?> _resolveBrewPrefix() async {
    if (brewPrefixOverride != null) return brewPrefixOverride!();
    final res = await _processRunner('brew', ['--prefix']);
    if (res.exitCode != 0) return null;
    return res.stdout.toString().trim();
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    try {
      // 1. brew update
      final updateProc = await _processRunner('brew', ['update']);
      if (updateProc.exitCode != 0 && verbose) {
        stderr.writeln('brew update warning: ${updateProc.stderr}');
      }

      // 2. brew upgrade
      final upgradeProc = await _processRunner('brew', ['upgrade']);
      if (upgradeProc.exitCode != 0) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'brew upgrade failed with exit code ${upgradeProc.exitCode}',
          errorMessage: upgradeProc.stderr.toString(),
        );
      }

      // 3. brew cleanup (also runs autoremove unless HOMEBREW_NO_AUTOREMOVE is set)
      final cleanupProc = await _processRunner('brew', ['cleanup']);
      if (verbose) {
        final cleanupOut = cleanupProc.stdout.toString().trim();
        if (cleanupOut.isNotEmpty) {
          stdout.writeln(cleanupOut);
        }
      }
      final cleanupNote = cleanupProc.exitCode == 0
          ? ''
          : ' (brew cleanup exited with code ${cleanupProc.exitCode})';
      if (cleanupProc.exitCode != 0) {
        final errOut = cleanupProc.stderr.toString().trim();
        warnDiagnostic(
          id,
          'brew cleanup exited with code ${cleanupProc.exitCode}',
          errOut.isNotEmpty ? errOut : null,
        );
      }

      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: true,
        message:
            'Installed Homebrew packages successfully upgraded$cleanupNote',
      );
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Homebrew package upgrade exception',
        errorMessage: e.toString(),
      );
    }
  }
}
