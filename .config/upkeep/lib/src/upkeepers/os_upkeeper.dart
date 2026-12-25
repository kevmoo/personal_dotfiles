import 'dart:io';

import '../models.dart';
import 'upkeeper.dart';

abstract class OsStrategy {
  Future<bool> isSupported();
  Future<UpkeepStatus> check(String upkeeperId, String displayName);
  Future<UpkeepResult> update(
    String upkeeperId,
    String displayName, {
    bool verbose = false,
  });
}

class GlinuxOsStrategy implements OsStrategy {
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  processRunner;
  final bool Function()? rebootRequiredChecker;

  GlinuxOsStrategy({this.processRunner, this.rebootRequiredChecker});

  Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) async {
    final runner = processRunner;
    if (runner != null) {
      return runner(executable, arguments);
    }
    return Process.run(executable, arguments);
  }

  @override
  Future<bool> isSupported() async {
    if (Platform.isMacOS) return false;
    if (Platform.isLinux) {
      if (Directory('/google/src').existsSync() ||
          File('/etc/glinux-release').existsSync()) {
        return true;
      }
      return await _hasCommand('gcertstatus');
    }
    return false;
  }

  @override
  Future<UpkeepStatus> check(String upkeeperId, String displayName) async {
    final issues = <String>[];
    final details = <String>[];

    // 1. Check gCert status
    try {
      final gcertResult = await _runProcess('gcertstatus', []);
      final finding = _gcertFinding(
        gcertResult.stdout.toString(),
        gcertResult.exitCode,
      );
      issues.addAll(finding.issues);
      details.addAll(finding.details);
    } catch (_) {
      // gcertstatus executable missing or error
    }

    // 2. Check pending reboot status
    if (_hasRebootRequired()) {
      issues.add('System reboot required');
      details.add('Reboot flag active (/var/run/reboot-required)');
    }

    // 3. Check gLinux updater status
    try {
      final updaterResult = await _runProcess('glinux-updater', ['--check']);
      final finding = _updaterFinding(
        updaterResult.stdout.toString(),
        updaterResult.exitCode,
      );
      issues.addAll(finding.issues);
      details.addAll(finding.details);
    } catch (_) {
      // glinux-updater not available or error
    }

    if (issues.isEmpty) {
      return UpkeepStatus(
        upkeeperId: upkeeperId,
        displayName: displayName,
        state: UpkeepState.upToDate,
        summary: 'gLinux Cloudtop system is up to date & gCert active',
        details: details,
      );
    }
    return UpkeepStatus(
      upkeeperId: upkeeperId,
      displayName: displayName,
      state: UpkeepState.outdated,
      summary: issues.join('; '),
      details: details,
    );
  }

  bool _hasRebootRequired() {
    final checker = rebootRequiredChecker;
    return checker != null
        ? checker()
        : (File('/var/run/reboot-required').existsSync() ||
              File('/run/reboot-required').existsSync());
  }

  @override
  Future<UpkeepResult> update(
    String upkeeperId,
    String displayName, {
    bool verbose = false,
  }) async {
    try {
      final gcertResult = await _runProcess('gcert', []);
      if (gcertResult.exitCode != 0) {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: false,
          message: 'gCert refresh failed (exit code ${gcertResult.exitCode})',
          errorMessage: gcertResult.stderr.toString(),
        );
      }

      final updaterResult = await _runProcess('sudo', [
        'glinux-updater',
        '-vF',
      ]);
      if (updaterResult.exitCode != 0) {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: false,
          message:
              'gLinux updater failed after refreshing gCert (exit code ${updaterResult.exitCode})',
          errorMessage: updaterResult.stderr.toString(),
        );
      }

      final checker = rebootRequiredChecker;
      final hasRebootRequired = checker != null
          ? checker()
          : (File('/var/run/reboot-required').existsSync() ||
                File('/run/reboot-required').existsSync());

      if (hasRebootRequired) {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: true,
          message: 'gCert refreshed and gLinux system updated successfully. WARNING: System reboot required (/var/run/reboot-required) — run "sudo reboot" when ready.',
        );
      } else {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: true,
          message: 'gCert refreshed and gLinux system updated successfully',
        );
      }
    } catch (e) {
      return UpkeepResult(
        upkeeperId: upkeeperId,
        displayName: displayName,
        success: false,
        message: 'Exception executing gcert refresh and gLinux update',
        errorMessage: e.toString(),
      );
    }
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

class OstreeOsStrategy implements OsStrategy {
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  processRunner;

  OstreeOsStrategy({this.processRunner});

  Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) async {
    final runner = processRunner;
    if (runner != null) {
      return runner(executable, arguments);
    }
    return Process.run(executable, arguments);
  }

  @override
  Future<bool> isSupported() async {
    if (Platform.isMacOS) return false;
    if (Platform.isLinux) {
      try {
        final result = await _runProcess('which', ['ujust']);
        return result.exitCode == 0;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  @override
  Future<UpkeepStatus> check(String upkeeperId, String displayName) async {
    try {
      final hasRpmOstree = await _hasCommand('rpm-ostree');
      if (hasRpmOstree) {
        final result = await _runProcess('rpm-ostree', ['upgrade', '--check']);
        if (result.exitCode == 0) {
          final output = result.stdout.toString();
          if (output.contains('No updates available')) {
            return UpkeepStatus(
              upkeeperId: upkeeperId,
              displayName: displayName,
              state: UpkeepState.upToDate,
              summary: 'OS system is up to date',
            );
          } else {
            return UpkeepStatus(
              upkeeperId: upkeeperId,
              displayName: displayName,
              state: UpkeepState.outdated,
              summary: 'OS system updates available (rpm-ostree)',
              details: [output.trim()],
            );
          }
        }
      }

      final hasUjust = await _hasCommand('ujust');
      if (hasUjust) {
        final statusResult = await _runProcess('rpm-ostree', ['status']);
        if (statusResult.exitCode == 0 &&
            statusResult.stdout.toString().contains('staged')) {
          return UpkeepStatus(
            upkeeperId: upkeeperId,
            displayName: displayName,
            state: UpkeepState.outdated,
            summary: 'OS system updates staged (reboot required)',
          );
        }

        return UpkeepStatus(
          upkeeperId: upkeeperId,
          displayName: displayName,
          state: UpkeepState.upToDate,
          summary: 'OS system is up to date (no staged updates)',
        );
      }

      return UpkeepStatus(
        upkeeperId: upkeeperId,
        displayName: displayName,
        state: UpkeepState.skipped,
        summary: 'No recognized OS updater found',
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: upkeeperId,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception checking OS updater',
        errorMessage: e.toString(),
      );
    }
  }

  @override
  Future<UpkeepResult> update(
    String upkeeperId,
    String displayName, {
    bool verbose = false,
  }) async {
    try {
      final proc = await _runProcess('ujust', ['update']);
      if (proc.exitCode == 0) {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: true,
          message: 'ujust update completed successfully',
        );
      } else {
        return UpkeepResult(
          upkeeperId: upkeeperId,
          displayName: displayName,
          success: false,
          message: 'ujust update failed with code ${proc.exitCode}',
          errorMessage: proc.stderr.toString(),
        );
      }
    } catch (e) {
      return UpkeepResult(
        upkeeperId: upkeeperId,
        displayName: displayName,
        success: false,
        message: 'Exception executing ujust update',
        errorMessage: e.toString(),
      );
    }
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

class MacOsStrategy implements OsStrategy {
  @override
  Future<bool> isSupported() async {
    return Platform.isMacOS;
  }

  @override
  Future<UpkeepStatus> check(String upkeeperId, String displayName) async {
    return UpkeepStatus(
      upkeeperId: upkeeperId,
      displayName: displayName,
      state: UpkeepState.skipped,
      summary: 'Skipped on macOS (native OS notifications active)',
    );
  }

  @override
  Future<UpkeepResult> update(
    String upkeeperId,
    String displayName, {
    bool verbose = false,
  }) async {
    return UpkeepResult(
      upkeeperId: upkeeperId,
      displayName: displayName,
      success: true,
      message: 'Skipped on macOS',
    );
  }
}

class OsUpkeeper implements Upkeeper {
  final List<OsStrategy> _strategies;

  OsUpkeeper({List<OsStrategy>? strategies})
    : _strategies =
          strategies ??
          [GlinuxOsStrategy(), OstreeOsStrategy(), MacOsStrategy()];

  @override
  String get id => 'os';

  @override
  String get displayName => 'OS System Updates';

  Future<OsStrategy?> _getActiveStrategy() async {
    for (final strategy in _strategies) {
      if (await strategy.isSupported()) {
        return strategy;
      }
    }
    return null;
  }

  @override
  Future<bool> isSupported() async {
    return (await _getActiveStrategy()) != null;
  }

  @override
  Future<UpkeepStatus> check() async {
    final strategy = await _getActiveStrategy();
    if (strategy == null) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.skipped,
        summary: 'No recognized OS updater found',
      );
    }
    return strategy.check(id, displayName);
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    final strategy = await _getActiveStrategy();
    if (strategy == null) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'No supported OS updater strategy active',
      );
    }
    return strategy.update(id, displayName, verbose: verbose);
  }
}

/// A section's contribution to the overall check: blocking issues plus
/// informational detail lines.
typedef _SectionFinding = ({List<String> issues, List<String> details});

/// Interprets `gcertstatus` output.
_SectionFinding _gcertFinding(String stdout, int exitCode) {
  if (exitCode != 0) {
    return (
      issues: ['gCert ticket inactive or expired'],
      details: ['gCert status check failed (exit code $exitCode): run gcert'],
    );
  }
  final match = RegExp(r'expires in (?:(\d+)h)?\s*(?:(\d+)m)?')
      .firstMatch(stdout);

  if (match != null && (match.group(1) != null || match.group(2) != null)) {
    final hoursStr = match.group(1);
    final minutesStr = match.group(2);
    final hours = hoursStr != null ? int.tryParse(hoursStr) ?? 0 : 0;
    final minutes = minutesStr != null ? int.tryParse(minutesStr) ?? 0 : 0;
    if (hours == 0 && minutes == 0) {
      return (
        issues: ['gCert ticket inactive or expired'],
        details: [stdout.trim()],
      );
    }
    if (hours < 4) {
      return (
        issues: ['gCert ticket expiring soon (${hours}h remaining)'],
        details: [stdout.trim()],
      );
    }
    return (
      issues: const [],
      details: [
        'gCert status: ${stdout.trim().split("\n").firstWhere((l) => l.contains('expires in'), orElse: () => 'OK')}',
      ],
    );
  }
  return (issues: const [], details: const []);
}

/// Interprets `glinux-updater --check` output.
_SectionFinding _updaterFinding(String stdout, int exitCode) {
  if (exitCode != 0) {
    return (
      issues: ['gLinux system check failed or outdated'],
      details: ['glinux-updater --check failed (exit code $exitCode)'],
    );
  }
  final trimmed = stdout.trim();
  if (trimmed.isNotEmpty && !trimmed.contains('completed successfully')) {
    return (
      issues: ['gLinux system updates required or pending'],
      details: [trimmed],
    );
  }
  return (
    issues: const [],
    details: [
      trimmed.isNotEmpty ? 'gLinux status: $trimmed' : 'gLinux status: OK',
    ],
  );
}
