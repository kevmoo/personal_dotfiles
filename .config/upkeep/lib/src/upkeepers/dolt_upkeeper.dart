import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class DoltUpkeeper implements Upkeeper {
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  _processRunner;

  final String? doltPathOverride;
  final bool? isCloudtopOverride;

  DoltUpkeeper({
    this._processRunner,
    this.doltPathOverride,
    this.isCloudtopOverride,
  });

  Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) async {
    final runner = _processRunner;
    if (runner != null) {
      return runner(executable, arguments);
    }
    return defaultProcessRunner(executable, arguments);
  }

  @override
  String get id => 'dolt';

  @override
  String get displayName => 'Dolt Go Binary';

  String _homeDir() => Platform.environment['HOME'] ?? Directory.current.path;

  String _doltPath() =>
      doltPathOverride ?? p.join(_homeDir(), 'go', 'bin', 'dolt');

  bool _isCloudtop() => isCloudtopHost(override: isCloudtopOverride);

  @override
  Future<bool> isSupported() async {
    // On systems with Homebrew (macOS / Bluefin), brew upkeepers manage dolt,
    // unless on cloudtop where we skip Homebrew and manage it via Go.
    final hasBrew = await _hasCommand('brew');
    if (hasBrew && !_isCloudtop()) return false;

    final doltExists = File(_doltPath()).existsSync();
    return doltExists || (_isCloudtop() && await _hasCommand('go'));
  }

  @override
  Future<UpkeepStatus> check() async {
    final doltFile = File(_doltPath());

    if (!doltFile.existsSync()) {
      if (_isCloudtop()) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.outdated,
          summary: 'Dolt binary not installed (run update to install via go)',
          details: ['Dolt: missing binary at ${_doltPath()}'],
        );
      }
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.upToDate,
        summary: 'Dolt binary not installed (not required on this host)',
      );
    }

    final ({String? outdatedItem, String detail}) finding;
    try {
      final result = await _runProcess(_doltPath(), ['version']);
      final output = result.stdout.toString() + result.stderr.toString();
      if (result.exitCode != 0) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: 'Dolt version check failed (exit code ${result.exitCode})',
          errorMessage: output.trim(),
        );
      }
      finding = _doltVersionFinding(output);
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Dolt: Error running version check',
        errorMessage: e.toString(),
      );
    }

    final outdatedItem = finding.outdatedItem;
    if (outdatedItem != null) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.outdated,
        summary: outdatedItem,
        details: [finding.detail],
      );
    }

    return UpkeepStatus(
      upkeeperId: id,
      displayName: displayName,
      state: UpkeepState.upToDate,
      summary: 'Dolt binary is up to date',
      details: [finding.detail],
    );
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    if (!File(_doltPath()).existsSync() && !_isCloudtop()) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: true,
        message: 'Dolt not installed on this host; nothing to do',
      );
    }

    ProcessResult? res;
    String? goError;
    try {
      res = await _runProcess('go', [
        'install',
        'github.com/dolthub/dolt/go/cmd/dolt@latest',
      ]);
      if (res.exitCode != 0) {
        goError = res.stderr.toString().trim();
      }
    } catch (e) {
      goError = e.toString();
    }

    if (res == null || res.exitCode != 0) {
      final isLinuxX64 =
          Platform.isLinux && Platform.version.contains('linux_x64');
      if (!isLinuxX64) {
        final error =
            'go install failed ($goError) and binary fallback is Linux x64 only';
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'Failed to upgrade: $error',
          errorMessage: error,
        );
      }
      final doltPath = _doltPath();
      res = await _runProcess('bash', [
        '-c',
        'set -euo pipefail; '
            'tmp=\$(mktemp -d); trap "rm -rf \\"\$tmp\\"" EXIT; '
            'mkdir -p "\$(dirname "\$1")"; '
            'curl -fsSL https://github.com/dolthub/dolt/releases/latest/download/dolt-linux-amd64.tar.gz '
            '| tar -xz -C "\$tmp"; '
            'install -m 755 "\$tmp/dolt-linux-amd64/bin/dolt" "\$1"',
        '--',
        doltPath,
      ]);
    }
    if (res.exitCode != 0) {
      final fallbackErr = res.stderr.toString().trim();
      final error = [
        if (goError != null && goError.isNotEmpty) 'go install: $goError',
        if (fallbackErr.isNotEmpty) 'binary fallback: $fallbackErr',
      ].join('; ');
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Failed to upgrade: $error',
        errorMessage: error,
      );
    }

    return UpkeepResult(
      upkeeperId: id,
      displayName: displayName,
      success: true,
      message: 'Upgraded Dolt successfully',
    );
  }

  Future<bool> _hasCommand(String command) async {
    try {
      final result = await _runProcess('which', [command]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

/// Classifies `dolt version` output (stdout+stderr combined) into an optional
/// outdated marker and a detail line.
({String? outdatedItem, String detail}) _doltVersionFinding(String output) {
  if (output.contains('Warning: you are on an old version of Dolt')) {
    final match = RegExp(r'The newest version is ([^\s.]+[\.\d]+)')
        .firstMatch(output);
    final newest = match != null ? match.group(1) : 'newer version';
    return (
      outdatedItem: 'Dolt update available -> $newest',
      detail: 'Dolt: ${output.trim()}',
    );
  }
  return (
    outdatedItem: null,
    detail: 'Dolt: ${output.trim().split('\n').first} (up to date)',
  );
}
