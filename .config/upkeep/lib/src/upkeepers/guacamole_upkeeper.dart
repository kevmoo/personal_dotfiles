import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

class GuacamoleUpkeeper implements Upkeeper {
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  processRunner;

  GuacamoleUpkeeper({this.processRunner});

  Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments,
  ) async {
    final runner = processRunner;
    if (runner != null) {
      return runner(executable, arguments);
    }
    return defaultProcessRunner(executable, arguments);
  }

  @override
  String get id => 'guacamole';

  @override
  String get displayName => 'Apache Guacamole Stack';

  @override
  Future<bool> isSupported() async {
    if (!Platform.isLinux) return false;
    try {
      final res = await _runProcess('which', ['podman']);
      if (res.exitCode != 0) return false;

      // Check if any guac Quadlet container file exists
      final home = Platform.environment['HOME'] ?? '';
      if (home.isEmpty) return false;
      final guacSvc = File('$home/.config/containers/systemd/guac.pod');
      return guacSvc.existsSync();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<UpkeepStatus> check() async {
    try {
      final res = await _runProcess('podman', [
        'auto-update',
        '--dry-run',
        '--format',
        'json',
      ]);

      if (res.exitCode != 0) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: 'Failed to run podman auto-update --dry-run',
          errorMessage: res.stderr.toString().trim(),
        );
      }

      final output = res.stdout.toString().trim();
      if (output.isEmpty) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.upToDate,
          summary: 'Guacamole stack is up to date',
        );
      }

      final List<dynamic> jsonList;
      try {
        final decoded = jsonDecode(output);
        if (decoded == null) {
          jsonList = const [];
        } else if (decoded is List<dynamic>) {
          jsonList = decoded;
        } else {
          throw FormatException(
            'Expected JSON array or null, got ${decoded.runtimeType}',
          );
        }
      } catch (e) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: 'Failed to parse podman auto-update output',
          errorMessage: e.toString(),
        );
      }

      final (:outdatedContainers, :failedContainers, :details) =
          _classifyContainers(jsonList);

      if (failedContainers.isNotEmpty) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: 'Update check failed for: ${failedContainers.join(', ')}',
          details: details,
          errorMessage:
              'Unexpected or failed podman auto-update status for: '
              '${failedContainers.join(', ')}',
        );
      }

      if (outdatedContainers.isNotEmpty) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.outdated,
          summary: 'Updates available for: ${outdatedContainers.join(', ')}',
          details: details,
        );
      }

      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.upToDate,
        summary: 'Guacamole stack is up to date',
        details: details,
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception checking Guacamole stack updates',
        errorMessage: e.toString(),
      );
    }
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    try {
      final res = await _runProcess('podman', ['auto-update']);
      final output = res.stdout.toString().trim();
      if (verbose && output.isNotEmpty) {
        stdout.writeln(output);
      }
      if (res.exitCode == 0) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: true,
          message:
              'Guacamole stack updated successfully via podman auto-update',
        );
      } else {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message:
              'Failed to update Guacamole stack (exit code ${res.exitCode})',
          errorMessage: res.stderr.toString().trim(),
        );
      }
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Exception updating Guacamole stack',
        errorMessage: e.toString(),
      );
    }
  }
}

/// Returns whether a `podman auto-update` entry belongs to the Guacamole stack.
bool _isGuacamoleContainer(String unit, String containerName) =>
    unit.toLowerCase().startsWith('guac') ||
    containerName.toLowerCase().startsWith('guac');

/// Classifies `podman auto-update --dry-run` entries for Guacamole stack
/// containers into outdated names, failed/unexpected names, and detail lines.
({
  List<String> outdatedContainers,
  List<String> failedContainers,
  List<String> details,
})
_classifyContainers(List<dynamic> jsonList) {
  final outdatedContainers = <String>[];
  final failedContainers = <String>[];
  final details = <String>[];

  for (final item in jsonList) {
    if (item is! Map<String, dynamic>) continue;
    final unit = item['Unit'] as String? ?? '';
    final containerName = item['ContainerName'] as String? ?? '';
    if (containerName.isEmpty) continue;
    if (!_isGuacamoleContainer(unit, containerName)) continue;

    final image = item['Image'] as String? ?? '';
    final updated = item['Updated'] as String? ?? '';
    if (updated == 'pending' || updated == 'true') {
      outdatedContainers.add(containerName);
      details.add('Container "$containerName" ($image) update is available');
    } else if (updated == 'false' || updated == 'up-to-date') {
      details.add('Container "$containerName" ($image) is up to date');
    } else if (updated == 'failed') {
      failedContainers.add(containerName);
      details.add('Container "$containerName" ($image) update check failed');
    } else {
      failedContainers.add(containerName);
      details.add(
        'Container "$containerName" ($image) has unexpected status: '
        '${updated.isEmpty ? '<empty>' : updated}',
      );
    }
  }

  return (
    outdatedContainers: outdatedContainers,
    failedContainers: failedContainers,
    details: details,
  );
}
