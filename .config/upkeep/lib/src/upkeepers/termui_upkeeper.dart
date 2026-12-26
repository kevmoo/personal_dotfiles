import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import '../models.dart';
import '../utils.dart';
import 'upkeeper.dart';

typedef _ReleaseInfo = ({Version version, String tag});

class TermuiUpkeeper implements Upkeeper {
  static const _repo = 'jtmcdole/termui';
  static const _tagPrefix = 'fterm-v';
  static const _serverAsset = 'termui_cast_server-linux-x64.tar.gz';
  static const _casterAsset = 'termui_cast-linux-x64.tar.gz';
  static const _serverService = 'guac-termui-cast.service';
  static const _casterService = 'termui-cast-shell.service';
  static const _healthzUrl = 'http://127.0.0.1:8420/healthz';
  static const _releasesEndpoint = 'repos/$_repo/releases?per_page=50';

  final ProcessRunner _processRunner;
  final String? homeDirOverride;
  final bool? isLinuxOverride;
  final Future<bool> Function()? healthzChecker;

  TermuiUpkeeper({
    ProcessRunner? processRunner,
    this.homeDirOverride,
    this.isLinuxOverride,
    this.healthzChecker,
  }) : _processRunner = processRunner ?? defaultProcessRunner;

  @override
  String get id => 'termui';

  @override
  String get displayName => 'TermUI Cast & fterm';

  String _homeDir() =>
      homeDirOverride ?? Platform.environment['HOME'] ?? Directory.current.path;

  String _installDir() => p.join(_homeDir(), '.local', 'share', 'termui-cast');

  @override
  Future<bool> isSupported() async {
    final isLinux = isLinuxOverride ?? Platform.isLinux;
    if (!isLinux) return false;
    return Directory(_installDir()).existsSync();
  }

  @override
  Future<UpkeepStatus> check() async {
    try {
      final installDir = _installDir();
      final installed = _readInstalledVersion(installDir);

      final (:release, :error) = await _fetchLatestStableRelease();
      if (release == null) {
        return UpkeepStatus(
          upkeeperId: id,
          displayName: displayName,
          state: UpkeepState.error,
          summary: error ?? 'Failed to determine latest fterm release',
        );
      }

      final behindMain = installed != null
          ? await _fetchCommitsBehindMain('$_tagPrefix$installed')
          : null;

      return _buildCheckStatus(
        id: id,
        displayName: displayName,
        installed: installed,
        latest: release,
        behindMain: behindMain,
      );
    } catch (e) {
      return UpkeepStatus(
        upkeeperId: id,
        displayName: displayName,
        state: UpkeepState.error,
        summary: 'Exception checking TermUI Cast status',
        errorMessage: e.toString(),
      );
    }
  }

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    Directory? tempDir;
    final installDir = _installDir();
    try {
      if (!Directory(installDir).existsSync()) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'TermUI Cast directory not found at $installDir',
        );
      }

      final installed = _readInstalledVersion(installDir);
      final (:release, :error) = await _fetchLatestStableRelease();
      if (release == null) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: error ?? 'Failed to determine latest fterm release',
        );
      }

      if (installed != null && installed >= release.version) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: true,
          message:
              'TermUI Cast is already on latest stable release ${release.tag}',
        );
      }

      tempDir = Directory.systemTemp.createTempSync('termui_upkeep_');
      final stageError = await _stageRelease(
        installDir,
        tempDir.path,
        release.tag,
      );
      if (stageError != null) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'Failed to stage ${release.tag}',
          errorMessage: stageError,
        );
      }

      final swapError = await _swapAndRestart(installDir);
      if (swapError != null) {
        return UpkeepResult(
          upkeeperId: id,
          displayName: displayName,
          success: false,
          message: 'Failed to deploy ${release.tag}',
          errorMessage: swapError,
        );
      }

      final fromLabel = installed != null ? ' from $_tagPrefix$installed' : '';
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: true,
        message:
            'Updated TermUI Cast$fromLabel to ${release.tag} '
            '(services restarted and healthy)',
      );
    } catch (e) {
      return UpkeepResult(
        upkeeperId: id,
        displayName: displayName,
        success: false,
        message: 'Exception updating TermUI Cast',
        errorMessage: e.toString(),
      );
    } finally {
      _deleteIfExists(tempDir);
      _deleteIfExists(Directory(p.join(installDir, 'server.new')));
      _deleteIfExists(Directory(p.join(installDir, 'caster.new')));
    }
  }

  Future<({_ReleaseInfo? release, String? error})>
  _fetchLatestStableRelease() async {
    final res = await _processRunner('gh', ['api', _releasesEndpoint]);
    if (res.exitCode != 0) {
      final err = res.stderr.toString().trim();
      return (
        release: null,
        error: err.isNotEmpty
            ? 'Failed to query GitHub releases: $err'
            : 'Failed to query GitHub releases (exit code ${res.exitCode})',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(res.stdout.toString());
    } catch (e) {
      return (release: null, error: 'Failed to parse GitHub releases JSON: $e');
    }
    if (decoded is! List<dynamic>) {
      return (
        release: null,
        error: 'Unexpected GitHub releases payload (expected JSON array)',
      );
    }

    final latest = _findLatestStableRelease(decoded);
    if (latest == null) {
      return (
        release: null,
        error:
            'No stable $_tagPrefix* release with Linux tarballs found on $_repo',
      );
    }
    return (release: latest, error: null);
  }

  Future<int?> _fetchCommitsBehindMain(String baseTag) async {
    final res = await _processRunner('gh', [
      'api',
      'repos/$_repo/compare/$baseTag...main',
    ]);
    if (res.exitCode != 0) return null;
    try {
      final decoded = jsonDecode(res.stdout.toString());
      if (decoded is Map<String, dynamic> && decoded['ahead_by'] is int) {
        return decoded['ahead_by'] as int;
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _stageRelease(
    String installDir,
    String tempDirPath,
    String tag,
  ) async {
    final downloadRes = await _processRunner('gh', [
      'release',
      'download',
      tag,
      '-R',
      _repo,
      '-p',
      _serverAsset,
      '-p',
      _casterAsset,
      '-D',
      tempDirPath,
    ]);
    if (downloadRes.exitCode != 0) {
      return _commandError('gh release download $tag', downloadRes);
    }

    final serverNew = Directory(p.join(installDir, 'server.new'));
    final casterNew = Directory(p.join(installDir, 'caster.new'));
    _resetDir(serverNew);
    _resetDir(casterNew);

    final serverTar = await _processRunner('tar', [
      '-xzf',
      p.join(tempDirPath, _serverAsset),
      '-C',
      serverNew.path,
    ]);
    if (serverTar.exitCode != 0) {
      return _commandError('tar extract $_serverAsset', serverTar);
    }

    _normalizeServerLayout(serverNew);
    if (!File(p.join(serverNew.path, 'termui_cast_server')).existsSync() ||
        !Directory(p.join(serverNew.path, 'web')).existsSync()) {
      return 'Staged server directory is missing termui_cast_server or web/';
    }

    final casterTar = await _processRunner('tar', [
      '-xzf',
      p.join(tempDirPath, _casterAsset),
      '-C',
      casterNew.path,
    ]);
    if (casterTar.exitCode != 0) {
      return _commandError('tar extract $_casterAsset', casterTar);
    }

    if (!File(p.join(casterNew.path, 'bin', 'termui_cast')).existsSync()) {
      return 'Staged caster directory is missing bin/termui_cast';
    }

    return null;
  }

  Future<String?> _swapAndRestart(String installDir) async {
    final stopRes = await _processRunner('systemctl', [
      '--user',
      'stop',
      _casterService,
      _serverService,
    ]);
    if (stopRes.exitCode != 0) {
      return _commandError('systemctl --user stop', stopRes);
    }

    final serverDir = Directory(p.join(installDir, 'server'));
    final serverNew = Directory(p.join(installDir, 'server.new'));
    final serverBak = Directory(p.join(installDir, 'server.bak'));
    final casterDir = Directory(p.join(installDir, 'caster'));
    final casterNew = Directory(p.join(installDir, 'caster.new'));
    final casterBak = Directory(p.join(installDir, 'caster.bak'));

    _deleteIfExists(serverBak);
    _deleteIfExists(casterBak);

    var serverTouched = false;
    var casterTouched = false;
    try {
      if (serverDir.existsSync()) serverDir.renameSync(serverBak.path);
      serverTouched = true;
      serverNew.renameSync(serverDir.path);
      if (casterDir.existsSync()) casterDir.renameSync(casterBak.path);
      casterTouched = true;
      casterNew.renameSync(casterDir.path);
    } catch (e) {
      await _rollbackSwap(
        installDir,
        restoreServer: serverTouched,
        restoreCaster: casterTouched,
      );
      return 'Swap failed ($e) (rolled back to previous version)';
    }

    final startError = await _startAndVerifyServices();
    if (startError != null) {
      await _rollbackSwap(installDir);
      return '$startError (rolled back to previous version)';
    }

    _deleteIfExists(serverBak);
    _deleteIfExists(casterBak);
    return null;
  }

  Future<String?> _startAndVerifyServices() async {
    final startServer = await _processRunner('systemctl', [
      '--user',
      'start',
      _serverService,
    ]);
    if (startServer.exitCode != 0) {
      return _commandError(
        'systemctl --user start $_serverService',
        startServer,
      );
    }

    final healthy = await (healthzChecker ?? _defaultHealthzCheck)();
    if (!healthy) {
      return '$_serverService did not respond healthy at $_healthzUrl';
    }

    final startCaster = await _processRunner('systemctl', [
      '--user',
      'start',
      _casterService,
    ]);
    if (startCaster.exitCode != 0) {
      return _commandError(
        'systemctl --user start $_casterService',
        startCaster,
      );
    }

    final activeRes = await _processRunner('systemctl', [
      '--user',
      'is-active',
      _serverService,
      _casterService,
    ]);
    if (activeRes.exitCode != 0) {
      return _commandError('systemctl --user is-active', activeRes);
    }

    return null;
  }

  Future<void> _rollbackSwap(
    String installDir, {
    bool restoreServer = true,
    bool restoreCaster = true,
  }) async {
    await _processRunner('systemctl', [
      '--user',
      'stop',
      _casterService,
      _serverService,
    ]);
    if (restoreServer) _restoreBackup(installDir, 'server');
    if (restoreCaster) _restoreBackup(installDir, 'caster');
    await _processRunner('systemctl', ['--user', 'start', _serverService]);
    await _processRunner('systemctl', ['--user', 'start', _casterService]);
  }

  Future<bool> _defaultHealthzCheck() async {
    for (var attempt = 0; attempt < 20; attempt++) {
      if (await _probeHealthz()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  static Future<bool> _probeHealthz() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.getUrl(Uri.parse(_healthzUrl));
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

/// Reads the installed `fterm` semantic version from
/// `server/web/version.json.gz` (or uncompressed `version.json`), returning
/// `null` when absent or unreadable.
Version? _readInstalledVersion(String installDir) {
  final webDir = p.join(installDir, 'server', 'web');
  final gzFile = File(p.join(webDir, 'version.json.gz'));
  final plainFile = File(p.join(webDir, 'version.json'));

  try {
    final String raw;
    if (gzFile.existsSync()) {
      raw = utf8.decode(gzip.decode(gzFile.readAsBytesSync()));
    } else if (plainFile.existsSync()) {
      raw = plainFile.readAsStringSync();
    } else {
      return null;
    }

    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic> && decoded['version'] is String) {
      return _tryParseVersion(decoded['version'] as String);
    }
  } catch (_) {}
  return null;
}

Version? _tryParseVersion(String raw) {
  try {
    return Version.parse(raw.trim());
  } catch (_) {
    return null;
  }
}

/// Returns the highest stable `fterm-v*` release that ships both Linux
/// tarballs, or `null` if none qualify.
_ReleaseInfo? _findLatestStableRelease(List<dynamic> releases) {
  _ReleaseInfo? latest;
  for (final item in releases) {
    final candidate = _parseStableRelease(item);
    if (candidate != null &&
        (latest == null || candidate.version > latest.version)) {
      latest = candidate;
    }
  }
  return latest;
}

_ReleaseInfo? _parseStableRelease(Object? item) {
  if (item is! Map<String, dynamic>) return null;
  if (item['draft'] == true || item['prerelease'] == true) return null;

  final tagName = item['tag_name'];
  if (tagName is! String || !tagName.startsWith(TermuiUpkeeper._tagPrefix)) {
    return null;
  }

  final version = _tryParseVersion(
    tagName.substring(TermuiUpkeeper._tagPrefix.length),
  );
  if (version == null || version.isPreRelease) return null;

  final assets = item['assets'];
  if (assets is! List<dynamic>) return null;
  final assetNames = {
    for (final asset in assets.whereType<Map<String, dynamic>>())
      if (asset['name'] case final String name) name,
  };
  if (!assetNames.contains(TermuiUpkeeper._serverAsset) ||
      !assetNames.contains(TermuiUpkeeper._casterAsset)) {
    return null;
  }

  return (version: version, tag: tagName);
}

String? _formatBehindMain(int? behind) => switch (behind) {
  null => null,
  0 => '0 commits behind main',
  1 => '1 commit behind main',
  final n => '$n commits behind main',
};

UpkeepStatus _buildCheckStatus({
  required String id,
  required String displayName,
  required Version? installed,
  required _ReleaseInfo latest,
  required int? behindMain,
}) {
  final behindText = _formatBehindMain(behindMain);

  if (installed == null) {
    return UpkeepStatus(
      upkeeperId: id,
      displayName: displayName,
      state: UpkeepState.outdated,
      summary: 'Installed fterm version unknown -> ${latest.version} available',
      details: [
        'Latest stable release: ${latest.tag}',
        'Could not read installed version from server/web/version.json(.gz)',
      ],
    );
  }

  final installedTag = '${TermuiUpkeeper._tagPrefix}$installed';
  if (installed < latest.version) {
    final behindSuffix = behindText != null ? ' ($behindText)' : '';
    return UpkeepStatus(
      upkeeperId: id,
      displayName: displayName,
      state: UpkeepState.outdated,
      summary: 'fterm $installed -> ${latest.version} available$behindSuffix',
      details: [
        'Installed: $installedTag',
        'Latest stable release: ${latest.tag}',
        if (behindText != null) 'FYI: $behindText (since $installedTag)',
      ],
    );
  }

  final summary = switch (behindMain) {
    final n? when n > 0 => 'fterm $installed is up to date (FYI: $behindText)',
    0 => 'fterm $installed is up to date (even with main)',
    _ => 'fterm $installed is up to date',
  };

  return UpkeepStatus(
    upkeeperId: id,
    displayName: displayName,
    state: UpkeepState.upToDate,
    summary: summary,
    details: [
      'Installed: $installedTag (latest stable release)',
      if (behindText != null)
        'FYI: $behindText (since $installedTag)'
      else
        'FYI: could not determine commits behind main',
    ],
  );
}

void _normalizeServerLayout(Directory serverNew) {
  final nestedBin = File(p.join(serverNew.path, 'bin', 'termui_cast_server'));
  final targetBin = File(p.join(serverNew.path, 'termui_cast_server'));
  if (nestedBin.existsSync()) {
    nestedBin.renameSync(targetBin.path);
    final binDir = Directory(p.join(serverNew.path, 'bin'));
    if (binDir.existsSync() && binDir.listSync().isEmpty) {
      binDir.deleteSync();
    }
  }
}

void _resetDir(Directory dir) {
  _deleteIfExists(dir);
  dir.createSync(recursive: true);
}

void _deleteIfExists(Directory? dir) {
  if (dir != null && dir.existsSync()) {
    dir.deleteSync(recursive: true);
  }
}

void _restoreBackup(String installDir, String name) {
  final live = Directory(p.join(installDir, name));
  final bak = Directory(p.join(installDir, '$name.bak'));
  try {
    if (!bak.existsSync()) {
      _deleteIfExists(live);
      return;
    }
    _deleteIfExists(live);
    bak.renameSync(live.path);
  } catch (e) {
    warnDiagnostic('termui', 'Failed to restore backup for $name', e);
  }
}

String _commandError(String label, ProcessResult res) {
  final err = res.stderr.toString().trim();
  return err.isNotEmpty
      ? '$label failed: $err'
      : '$label failed (exit code ${res.exitCode})';
}
