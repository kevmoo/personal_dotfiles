import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  late Directory tempHome;
  late Directory installDir;

  setUp(() {
    tempHome = Directory.systemTemp.createTempSync('termui_upkeeper_test_');
    installDir = Directory(
      p.join(tempHome.path, '.local', 'share', 'termui-cast'),
    );
  });

  tearDown(() {
    if (tempHome.existsSync()) {
      tempHome.deleteSync(recursive: true);
    }
  });

  void seedInstall({required String version, bool gzipped = true}) {
    final webDir = Directory(p.join(installDir.path, 'server', 'web'))
      ..createSync(recursive: true);
    File(p.join(installDir.path, 'server', 'termui_cast_server'))
        .writeAsStringSync('server-$version');
    final payload = jsonEncode({
      'app_name': 'fterm',
      'version': version,
      'package_name': 'fterm',
    });
    if (gzipped) {
      File(p.join(webDir.path, 'version.json.gz'))
          .writeAsBytesSync(gzip.encode(utf8.encode(payload)));
    } else {
      File(p.join(webDir.path, 'version.json')).writeAsStringSync(payload);
    }
    Directory(p.join(installDir.path, 'caster', 'bin'))
        .createSync(recursive: true);
    File(p.join(installDir.path, 'caster', 'bin', 'termui_cast'))
        .writeAsStringSync('caster-$version');
  }

  String sampleReleasesJson({
    String latestStable = '0.9.0',
    bool includeIncompleteNewer = false,
  }) {
    final releases = <Map<String, dynamic>>[
      // Non-fterm monorepo package release with higher tag version.
      {
        'tag_name': 'termui-v0.22.0',
        'draft': false,
        'prerelease': false,
        'assets': <dynamic>[],
      },
      // Draft and prerelease fterm tags should be ignored.
      {
        'tag_name': 'fterm-v9.0.0',
        'draft': true,
        'prerelease': false,
        'assets': [
          {'name': 'termui_cast_server-linux-x64.tar.gz'},
          {'name': 'termui_cast-linux-x64.tar.gz'},
        ],
      },
      {
        'tag_name': 'fterm-v1.0.0-beta.1',
        'draft': false,
        'prerelease': true,
        'assets': [
          {'name': 'termui_cast_server-linux-x64.tar.gz'},
          {'name': 'termui_cast-linux-x64.tar.gz'},
        ],
      },
      if (includeIncompleteNewer)
        {
          'tag_name': 'fterm-v0.10.0',
          'draft': false,
          'prerelease': false,
          'assets': [
            {'name': 'fterm-web.tar.gz'},
          ],
        },
      {
        'tag_name': 'fterm-v$latestStable',
        'draft': false,
        'prerelease': false,
        'assets': [
          {'name': 'fterm-web.tar.gz'},
          {'name': 'termui_cast_server-linux-x64.tar.gz'},
          {'name': 'termui_cast-linux-x64.tar.gz'},
        ],
      },
      {
        'tag_name': 'fterm-v0.7.0',
        'draft': false,
        'prerelease': false,
        'assets': [
          {'name': 'termui_cast_server-linux-x64.tar.gz'},
          {'name': 'termui_cast-linux-x64.tar.gz'},
        ],
      },
    ];
    return jsonEncode(releases);
  }

  group('TermuiUpkeeper.isSupported', () {
    test('returns true on Linux when install directory exists', () async {
      installDir.createSync(recursive: true);
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
      );
      check(await upkeeper.isSupported()).isTrue;
    });

    test('returns false when install directory is missing', () async {
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
      );
      check(await upkeeper.isSupported()).isFalse;
    });

    test('returns false on non-Linux hosts', () async {
      installDir.createSync(recursive: true);
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: false,
      );
      check(await upkeeper.isSupported()).isFalse;
    });
  });

  group('TermuiUpkeeper.check', () {
    test('reports upToDate with FYI commit count when on latest release but behind main', () async {
      seedInstall(version: '0.9.0');
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (exe == 'gh' &&
              args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(
              0,
              0,
              sampleReleasesJson(includeIncompleteNewer: true),
              '',
            );
          }
          if (exe == 'gh' &&
              args.contains(
                'repos/jtmcdole/termui/compare/fterm-v0.9.0...main',
              )) {
            return ProcessResult(0, 0, jsonEncode({'ahead_by': 12}), '');
          }
          return ProcessResult(0, 1, '', 'unexpected command: $exe $args');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary)
          .equals('fterm 0.9.0 is up to date (FYI: 12 commits behind main)');
      check(status.details).deepEquals([
        'Installed: fterm-v0.9.0 (latest stable release)',
        'FYI: 12 commits behind main (since fterm-v0.9.0)',
      ]);
    });

    test('reports upToDate and even with main when ahead_by is 0', () async {
      seedInstall(version: '0.9.0');
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          if (args.contains(
            'repos/jtmcdole/termui/compare/fterm-v0.9.0...main',
          )) {
            return ProcessResult(0, 0, jsonEncode({'ahead_by': 0}), '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary)
          .equals('fterm 0.9.0 is up to date (even with main)');
      check(status.details)
          .contains('FYI: 0 commits behind main (since fterm-v0.9.0)');
    });

    test('reads uncompressed version.json and singularizes 1 commit', () async {
      seedInstall(version: '0.9.0', gzipped: false);
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          if (args.contains(
            'repos/jtmcdole/termui/compare/fterm-v0.9.0...main',
          )) {
            return ProcessResult(0, 0, jsonEncode({'ahead_by': 1}), '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).contains('1 commit behind main');
    });

    test('reports outdated when a newer stable release exists', () async {
      seedInstall(version: '0.7.0');
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          if (args.contains(
            'repos/jtmcdole/termui/compare/fterm-v0.7.0...main',
          )) {
            return ProcessResult(0, 0, jsonEncode({'ahead_by': 50}), '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary)
          .equals('fterm 0.7.0 -> 0.9.0 available (50 commits behind main)');
      check(status.details).deepEquals([
        'Installed: fterm-v0.7.0',
        'Latest stable release: fterm-v0.9.0',
        'FYI: 50 commits behind main (since fterm-v0.7.0)',
      ]);
    });

    test('reports outdated when installed version file is missing', () async {
      installDir.createSync(recursive: true);
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('unknown -> 0.9.0 available');
    });

    test('degrades gracefully when compare API fails', () async {
      seedInstall(version: '0.9.0');
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async {
          if (args.contains('repos/jtmcdole/termui/releases?per_page=50')) {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          return ProcessResult(0, 1, '', 'not found');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).equals('fterm 0.9.0 is up to date');
      check(status.details)
          .contains('FYI: could not determine commits behind main');
    });

    test('reports error when GitHub releases query fails', () async {
      seedInstall(version: '0.9.0');
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        processRunner: (exe, args) async =>
            ProcessResult(0, 1, '', 'network offline'),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.error);
      check(status.summary).contains('network offline');
    });
  });

  group('TermuiUpkeeper.update', () {
    test(
      'returns no-op success when already on latest stable release',
      () async {
        seedInstall(version: '0.9.0');
        final calls = <List<String>>[];
        final upkeeper = TermuiUpkeeper(
          homeDirOverride: tempHome.path,
          isLinuxOverride: true,
          processRunner: (exe, args) async {
            calls.add([exe, ...args]);
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          },
        );

        final result = await upkeeper.update();
        check(result.success).isTrue;
        check(result.message)
            .contains('already on latest stable release fterm-v0.9.0');
        check(calls).length.equals(1);
      },
    );

    test('stages tarballs, normalizes server layout, swaps, restarts, and cleans .bak', () async {
      seedInstall(version: '0.7.0');
      final commands = <List<String>>[];
      final upkeeper = TermuiUpkeeper(
        homeDirOverride: tempHome.path,
        isLinuxOverride: true,
        healthzChecker: () async => true,
        processRunner: (exe, args) async {
          commands.add([exe, ...args]);
          if (exe == 'gh' && args.first == 'api') {
            return ProcessResult(0, 0, sampleReleasesJson(), '');
          }
          if (exe == 'gh' && args.first == 'release') {
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'tar') {
            final archive = args[1];
            final dest = args[3];
            if (archive.endsWith('termui_cast_server-linux-x64.tar.gz')) {
              Directory(p.join(dest, 'bin')).createSync(recursive: true);
              File(p.join(dest, 'bin', 'termui_cast_server'))
                  .writeAsStringSync('server-0.9.0');
              final web = Directory(p.join(dest, 'web'))
                ..createSync(recursive: true);
              File(p.join(web.path, 'version.json.gz')).writeAsBytesSync(
                gzip.encode(utf8.encode(jsonEncode({'version': '0.9.0'}))),
              );
            } else {
              Directory(p.join(dest, 'bin')).createSync(recursive: true);
              File(p.join(dest, 'bin', 'termui_cast'))
                  .writeAsStringSync('caster-0.9.0');
            }
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'systemctl') {
            return ProcessResult(0, 0, 'active\nactive\n', '');
          }
          return ProcessResult(0, 1, '', 'unexpected: $exe $args');
        },
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(result.message).contains('fterm-v0.7.0 to fterm-v0.9.0');

      // Verify swapped live artifacts and normalized server binary path.
      check(
        File(p.join(installDir.path, 'server', 'termui_cast_server'))
            .readAsStringSync(),
      ).equals('server-0.9.0');
      check(Directory(p.join(installDir.path, 'server', 'bin')).existsSync())
          .isFalse;
      check(
        File(p.join(installDir.path, 'caster', 'bin', 'termui_cast'))
            .readAsStringSync(),
      ).equals('caster-0.9.0');

      // Verify .bak and .new directories were cleaned up.
      check(Directory(p.join(installDir.path, 'server.bak')).existsSync())
          .isFalse;
      check(Directory(p.join(installDir.path, 'caster.bak')).existsSync())
          .isFalse;
      check(Directory(p.join(installDir.path, 'server.new')).existsSync())
          .isFalse;
      check(Directory(p.join(installDir.path, 'caster.new')).existsSync())
          .isFalse;

      // Verify service stop -> start server -> start caster -> is-active order.
      final systemctlCalls = commands
          .where((c) => c.first == 'systemctl')
          .toList();
      check(systemctlCalls).deepEquals([
        [
          'systemctl',
          '--user',
          'stop',
          'termui-cast-shell.service',
          'guac-termui-cast.service',
        ],
        ['systemctl', '--user', 'start', 'guac-termui-cast.service'],
        ['systemctl', '--user', 'start', 'termui-cast-shell.service'],
        [
          'systemctl',
          '--user',
          'is-active',
          'guac-termui-cast.service',
          'termui-cast-shell.service',
        ],
      ]);
    });

    test(
      'rolls back to previous server and caster directories when healthz fails',
      () async {
        seedInstall(version: '0.7.0');
        final upkeeper = TermuiUpkeeper(
          homeDirOverride: tempHome.path,
          isLinuxOverride: true,
          healthzChecker: () async => false,
          processRunner: (exe, args) async {
            if (exe == 'gh' && args.first == 'api') {
              return ProcessResult(0, 0, sampleReleasesJson(), '');
            }
            if (exe == 'gh' && args.first == 'release') {
              return ProcessResult(0, 0, '', '');
            }
            if (exe == 'tar') {
              final archive = args[1];
              final dest = args[3];
              if (archive.endsWith('termui_cast_server-linux-x64.tar.gz')) {
                Directory(p.join(dest, 'bin')).createSync(recursive: true);
                File(p.join(dest, 'bin', 'termui_cast_server'))
                    .writeAsStringSync('server-0.9.0-broken');
                Directory(p.join(dest, 'web')).createSync(recursive: true);
              } else {
                Directory(p.join(dest, 'bin')).createSync(recursive: true);
                File(p.join(dest, 'bin', 'termui_cast'))
                    .writeAsStringSync('caster-0.9.0-broken');
              }
              return ProcessResult(0, 0, '', '');
            }
            if (exe == 'systemctl') {
              return ProcessResult(0, 0, '', '');
            }
            return ProcessResult(0, 1, '', 'unexpected');
          },
        );

        final result = await upkeeper.update();
        check(result.success).isFalse;
        check(result.errorMessage).isNotNull().contains('rolled back');

        // Previous v0.7.0 files must be restored.
        check(
          File(p.join(installDir.path, 'server', 'termui_cast_server'))
              .readAsStringSync(),
        ).equals('server-0.7.0');
        check(
          File(p.join(installDir.path, 'caster', 'bin', 'termui_cast'))
              .readAsStringSync(),
        ).equals('caster-0.7.0');
      },
    );
  });
}
