import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('JsHygieneUpkeeper', () {
    late Directory tempHome;
    late String home;
    late DateTime fixedNow;

    setUp(() async {
      tempHome = await Directory.systemTemp.createTemp('js_hygiene_test_');
      home = tempHome.path;
      fixedNow = DateTime.now();
    });

    tearDown(() async {
      if (tempHome.existsSync()) {
        await tempHome.delete(recursive: true);
      }
    });

    ProcessRunner runnerWithoutExecutables({Set<String> present = const {}}) =>
        (exe, args) async {
          if (exe == 'which' && args.isNotEmpty) {
            return ProcessResult(
              0,
              present.contains(args.first) ? 0 : 1,
              present.contains(args.first) ? '/usr/bin/${args.first}\n' : '',
              '',
            );
          }
          return Process.run(exe, args);
        };

    test('isSupported is false with no JS footprint or executables', () async {
      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(),
        now: () => fixedNow,
      );
      check(await upkeeper.isSupported()).isFalse;
    });

    test('isSupported is true when ~/.npm exists', () async {
      Directory(p.join(home, '.npm')).createSync();
      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(),
        now: () => fixedNow,
      );
      check(await upkeeper.isSupported()).isTrue;
    });

    test(
      'isSupported is true when an emsdk node directory exists under ~/github',
      () async {
        Directory(p.join(home, 'github', 'emsdk', 'node', '20.18.0_64bit'))
            .createSync(recursive: true);
        final upkeeper = JsHygieneUpkeeper(
          homeDirOverride: () => home,
          processRunner: runnerWithoutExecutables(),
          now: () => fixedNow,
        );
        check(await upkeeper.isSupported()).isTrue;
      },
    );

    test('auto-strips bundled npm and bin shims from emsdk node toolchains '
        'while preserving bin/node and corepack', () async {
      final node20 = _createEmsdkNodeToolchain(
        p.join(
          home,
          'github',
          'dart-sdk',
          'core',
          'worktree-a',
          'sdk',
          'third_party',
          'emsdk',
          'node',
          '20.18.0_64bit',
        ),
        includeCorepack: true,
      );
      final node14 = _createEmsdkNodeToolchain(
        p.join(
          home,
          'github',
          'dart-sdk',
          'core',
          'worktree-a',
          'sdk',
          'third_party',
          'emsdk',
          'node',
          '14.18.2_64bit',
        ),
      );
      // Standalone emsdk checkout with only a leftover dangling bin/npm link.
      final danglingNode = Directory(
        p.join(home, 'github', 'emsdk', 'node', '18.20.0_64bit', 'bin'),
      )..createSync(recursive: true);
      File(p.join(danglingNode.path, 'node')).writeAsStringSync('#!/bin/sh');
      Link(p.join(danglingNode.path, 'npm'))
          .createSync('../lib/node_modules/npm/bin/npm-cli.js');

      // Already-stripped emsdk node toolchain should be ignored.
      final cleanBin = Directory(
        p.join(
          home,
          'github',
          'dart-sdk',
          'core',
          'clean-tree',
          'sdk',
          'third_party',
          'emsdk',
          'node',
          '20.18.0_64bit',
          'bin',
        ),
      )..createSync(recursive: true);
      File(p.join(cleanBin.path, 'node')).writeAsStringSync('#!/bin/sh');

      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(),
        now: () => fixedNow,
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('3 emsdk bundled npm install(s)');
      check(status.details).any(.it()..contains('worktree-a'));
      check(status.details).any(.it()..contains('14.18.2_64bit'));
      check(status.details).any(.it()..contains('18.20.0_64bit'));
      check(status.details).every(.it()..not(.it()..contains('clean-tree')));

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(result.message).contains('3 emsdk bundled npm install(s)');

      // Bundled npm and shims are removed across all three toolchains.
      for (final dir in [node20, node14]) {
        check(
          Directory(p.join(dir.path, 'lib', 'node_modules', 'npm'))
              .existsSync(),
        ).isFalse;
        check(
          FileSystemEntity.typeSync(
            p.join(dir.path, 'bin', 'npm'),
            followLinks: false,
          ),
        ).equals(FileSystemEntityType.notFound);
        check(
          FileSystemEntity.typeSync(
            p.join(dir.path, 'bin', 'npx'),
            followLinks: false,
          ),
        ).equals(FileSystemEntityType.notFound);
        check(File(p.join(dir.path, 'bin', 'node')).existsSync()).isTrue;
      }
      check(
        FileSystemEntity.typeSync(
          p.join(danglingNode.path, 'npm'),
          followLinks: false,
        ),
      ).equals(FileSystemEntityType.notFound);
      check(File(p.join(danglingNode.path, 'node')).existsSync()).isTrue;

      // Corepack remains untouched.
      check(
        Directory(p.join(node20.path, 'lib', 'node_modules', 'corepack'))
            .existsSync(),
      ).isTrue;
      check(
        FileSystemEntity.typeSync(
          p.join(node20.path, 'bin', 'corepack'),
          followLinks: false,
        ),
      ).equals(FileSystemEntityType.link);

      final after = await upkeeper.check();
      check(after.state).equals(UpkeepState.upToDate);
    });

    test('auto-cleans stale _npx, stale aube virtual-store, and dangling mise npm symlinks', () async {
      // Stale _npx entry (20d old) vs fresh entry (1d old).
      final staleNpx = Directory(p.join(home, '.npm', '_npx', 'old_hash'))
        ..createSync(recursive: true);
      final freshNpx = Directory(p.join(home, '.npm', '_npx', 'fresh_hash'))
        ..createSync(recursive: true);

      // Stale aube virtual-store entry (no symlinks pointing into it).
      final staleAube = Directory(
        p.join(home, '.cache', 'aube', 'virtual-store', 'cross-spawn@7.0.6'),
      )..createSync(recursive: true);

      // Dangling symlinks inside ~/.local/share/mise/installs/npm-tailwindcss.
      final tailwindDir = Directory(
        p.join(home, '.local', 'share', 'mise', 'installs', 'npm-tailwindcss'),
      )..createSync(recursive: true);
      Link(p.join(tailwindDir.path, '4')).createSync('./4.3.0');
      Link(p.join(tailwindDir.path, 'latest')).createSync('./4.3.0');

      // Backdate stale dirs by passing a future `now` and keeping freshNpx newer.
      // We set mtime on stale dirs explicitly via `touch -t`.
      await _setOldMtime(staleNpx.path);
      await _setOldMtime(staleAube.path);
      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(),
        now: () => fixedNow,
        npxMaxAge: const Duration(days: 7),
        aubeMaxAge: const Duration(days: 7),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('1 stale _npx cache(s)');
      check(status.summary).contains('1 stale aube store entry/entries');
      check(status.summary).contains('2 dangling mise npm symlink(s)');

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(staleNpx.existsSync()).isFalse;
      check(freshNpx.existsSync()).isTrue;
      check(staleAube.existsSync()).isFalse;
      check(tailwindDir.existsSync()).isFalse;

      final after = await upkeeper.check();
      check(after.state).equals(UpkeepState.upToDate);
    });

    test(
      'preserves directly and transitively linked aube virtual-store entries '
      'while reaping unreachable aged entries',
      () async {
        final virtualStore = p.join(home, '.cache', 'aube', 'virtual-store');
        final directEntry = Directory(
          p.join(virtualStore, 'direct@1.0.0', 'node_modules', 'direct'),
        )..createSync(recursive: true);
        final transitiveEntry = Directory(
          p.join(
            virtualStore,
            'transitive@1.0.0',
            'node_modules',
            'transitive',
          ),
        )..createSync(recursive: true);
        final orphanEntry = Directory(
          p.join(virtualStore, 'orphan@1.0.0', 'node_modules', 'orphan'),
        )..createSync(recursive: true);

        // Link direct -> transitive -> direct (cycle) inside virtual-store.
        Link(p.join(virtualStore, 'direct@1.0.0', 'node_modules', 'transitive'))
            .createSync('../../transitive@1.0.0/node_modules/transitive');
        Link(p.join(virtualStore, 'transitive@1.0.0', 'node_modules', 'direct'))
            .createSync('../../direct@1.0.0/node_modules/direct');

        final directRoot = Directory(p.join(virtualStore, 'direct@1.0.0'));
        final transitiveRoot = Directory(
          p.join(virtualStore, 'transitive@1.0.0'),
        );
        final orphanRoot = Directory(p.join(virtualStore, 'orphan@1.0.0'));
        await _setOldMtime(directRoot.path);
        await _setOldMtime(transitiveRoot.path);
        await _setOldMtime(orphanRoot.path);

        final toolLinkDir = Directory(
          p.join(
            home,
            '.local',
            'share',
            'mise',
            'installs',
            'npm-demo',
            '1.0.0',
            'node_modules',
          ),
        )..createSync(recursive: true);
        Link(p.join(toolLinkDir.path, 'direct')).createSync(directEntry.path);

        final upkeeper = JsHygieneUpkeeper(
          homeDirOverride: () => home,
          processRunner: runnerWithoutExecutables(),
          now: () => fixedNow,
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.outdated);
        check(status.summary).contains('1 stale aube store entry/entries');

        final result = await upkeeper.update();
        check(result.success).isTrue;
        check(directEntry.existsSync()).isTrue;
        check(transitiveEntry.existsSync()).isTrue;
        check(orphanEntry.existsSync()).isFalse;
        check(orphanRoot.existsSync()).isFalse;

        final after = await upkeeper.check();
        check(after.state).equals(UpkeepState.upToDate);
      },
    );

    test(
      'flags orphaned ~/.yarn and lagging mise Node bundled npm as needsTriage',
      () async {
        Directory(p.join(home, '.yarn', 'berry')).createSync(recursive: true);
        File(
            p.join(
              home,
              '.local',
              'share',
              'mise',
              'installs',
              'node',
              '22.24.0',
              'lib',
              'node_modules',
              'npm',
              'package.json',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(jsonEncode({'name': 'npm', 'version': '10.9.4'}));
        File(
            p.join(
              home,
              '.local',
              'share',
              'mise',
              'installs',
              'node',
              '24.24.0',
              'lib',
              'node_modules',
              'npm',
              'package.json',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({'name': 'npm', 'version': '11.21.3'}),
          );

        final upkeeper = JsHygieneUpkeeper(
          homeDirOverride: () => home,
          processRunner: runnerWithoutExecutables(),
          now: () => fixedNow,
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.needsTriage);
        check(status.summary).contains('orphaned ~/.yarn cache');
        check(status.summary).contains('1 Node install(s) with old npm');
        check(status.details).any(
          .it()
            ..contains('Node 22.24.0')
            ..contains('10.9.4'),
        );
        check(status.details)
            .every(.it()..not(.it()..contains('Node 24.24.0')));

        // Default update refuses to delete triage-only items.
        final updateRes = await upkeeper.update();
        check(updateRes.success).isFalse;
        check(Directory(p.join(home, '.yarn')).existsSync()).isTrue;
      },
    );

    test('dormant repo node_modules are triaged by default and only gitignored '
        'untracked dirs are deleted with cleanup: true', () async {
      // Repo 1: gitignored, untracked, has package.json -> cleanup-eligible.
      final ignoredRepo = await _initGitRepo(
        p.join(home, 'github', 'ignored-app'),
        gitignore: 'node_modules/\n',
      );
      File(p.join(ignoredRepo.path, 'package.json')).writeAsStringSync('{}');
      final ignoredNm = Directory(p.join(ignoredRepo.path, 'node_modules'))
        ..createSync();
      await _setOldMtime(ignoredNm.path);

      // Repo 2: NOT gitignored -> must never be auto-deleted even with --cleanup.
      final unignoredRepo = await _initGitRepo(
        p.join(home, 'github', 'unignored-app'),
      );
      File(p.join(unignoredRepo.path, 'package.json')).writeAsStringSync('{}');
      final unignoredNm = Directory(p.join(unignoredRepo.path, 'node_modules'))
        ..createSync();
      await _setOldMtime(unignoredNm.path);

      // Repo 3: recent node_modules -> should not be flagged at all.
      final activeRepo = await _initGitRepo(
        p.join(home, 'github', 'active-app'),
        gitignore: 'node_modules/\n',
      );
      File(p.join(activeRepo.path, 'package.json')).writeAsStringSync('{}');
      Directory(p.join(activeRepo.path, 'node_modules')).createSync();

      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(present: {'node'}),
        now: () => fixedNow,
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.needsTriage);
      check(status.summary).contains('2 dormant repo node_modules');
      check(status.actionHint)
          .isNotNull()
          .contains('upkeep update js_hygiene --cleanup');
      check(status.details).any(.it()..contains('ignored-app/node_modules'));
      check(status.details).any(
        .it()
          ..contains('unignored-app/node_modules')
          ..contains('not gitignored'),
      );
      check(status.details).every(.it()..not(.it()..contains('active-app')));

      // Without cleanup: neither deleted.
      final dryUpdate = await upkeeper.update();
      check(dryUpdate.success).isFalse;
      check(ignoredNm.existsSync()).isTrue;
      check(unignoredNm.existsSync()).isTrue;

      // With cleanup: only gitignored dormant dir deleted.
      final cleanupRes = await upkeeper.update(cleanup: true);
      check(cleanupRes.success).isTrue;
      check(cleanupRes.message).contains('1 dormant repo node_modules');
      check(cleanupRes.message).contains('1 triage item(s)');
      check(ignoredNm.existsSync()).isFalse;
      check(unignoredNm.existsSync()).isTrue;
    });

    test('scans configured js_hygiene_roots* layers for dormant node_modules '
        'and emsdk toolchains using the 14-day default threshold', () async {
      final upkeepDir = Directory(p.join(home, '.config', 'upkeep'))
        ..createSync(recursive: true);
      File(p.join(upkeepDir.path, 'js_hygiene_roots')).writeAsStringSync(
        '# Shared extra root\n'
        'work\n',
      );
      File(p.join(upkeepDir.path, 'js_hygiene_roots.corp')).writeAsStringSync(
        '~/corp_repos\n'
        'work\n', // duplicate of base layer
      );
      File(p.join(upkeepDir.path, 'js_hygiene_roots.local'))
          .writeAsStringSync('missing_dir\n');

      // 20-day-old dormant repo under ~/work (>14d default threshold).
      final workRepo = await _initGitRepo(
        p.join(home, 'work', 'stale-web'),
        gitignore: 'node_modules/\n',
      );
      File(p.join(workRepo.path, 'package.json')).writeAsStringSync('{}');
      final workNm = Directory(p.join(workRepo.path, 'node_modules'))
        ..createSync();
      await _setOldMtime(workNm.path, daysAgo: 20);

      // 5-day-old repo under ~/corp_repos (<14d default) -> not flagged.
      final freshCorpRepo = await _initGitRepo(
        p.join(home, 'corp_repos', 'active-app'),
        gitignore: 'node_modules/\n',
      );
      File(p.join(freshCorpRepo.path, 'package.json')).writeAsStringSync('{}');
      final freshCorpNm = Directory(p.join(freshCorpRepo.path, 'node_modules'))
        ..createSync();
      await _setOldMtime(freshCorpNm.path, daysAgo: 5);

      // emsdk toolchain under ~/corp_repos -> auto-detected & stripped.
      final corpEmsdkNode = _createEmsdkNodeToolchain(
        p.join(
          home,
          'corp_repos',
          'sdk-app',
          'third_party',
          'emsdk',
          'node',
          '20.18.0_64bit',
        ),
      );

      final upkeeper = JsHygieneUpkeeper(
        homeDirOverride: () => home,
        processRunner: runnerWithoutExecutables(),
        now: () => fixedNow,
      );

      check(await upkeeper.isSupported()).isTrue;
      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('1 emsdk bundled npm install(s)');
      check(status.summary).contains('1 dormant repo node_modules');
      check(status.details).any(.it()..contains('work/stale-web/node_modules'));
      check(status.details).any(.it()..contains('corp_repos/sdk-app'));
      check(status.details).every(.it()..not(.it()..contains('active-app')));

      final result = await upkeeper.update(cleanup: true);
      check(result.success).isTrue;
      check(workNm.existsSync()).isFalse;
      check(freshCorpNm.existsSync()).isTrue;
      check(
        Directory(p.join(corpEmsdkNode.path, 'lib', 'node_modules', 'npm'))
            .existsSync(),
      ).isFalse;
      check(File(p.join(corpEmsdkNode.path, 'bin', 'node')).existsSync())
          .isTrue;

      final after = await upkeeper.check();
      check(after.state).equals(UpkeepState.upToDate);
    });
  });
}

Future<void> _setOldMtime(String path, {int daysAgo = 90}) async {
  final old = DateTime.now().subtract(Duration(days: daysAgo));
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${old.year}${two(old.month)}${two(old.day)}${two(old.hour)}${two(old.minute)}';
  final res = await Process.run('touch', ['-t', stamp, path]);
  check(res.exitCode, because: '${res.stderr}').equals(0);
}

Future<Directory> _initGitRepo(String path, {String? gitignore}) async {
  final dir = Directory(path)..createSync(recursive: true);
  final init = await Process.run('git', ['init', '-q'], workingDirectory: path);
  check(init.exitCode, because: '${init.stderr}').equals(0);
  if (gitignore != null) {
    File(p.join(path, '.gitignore')).writeAsStringSync(gitignore);
  }
  return dir;
}

Directory _createEmsdkNodeToolchain(
  String nodeDirPath, {
  bool includeCorepack = false,
}) {
  final nodeDir = Directory(nodeDirPath)..createSync(recursive: true);
  final binDir = Directory(p.join(nodeDirPath, 'bin'))..createSync();
  final npmBinDir = Directory(
    p.join(nodeDirPath, 'lib', 'node_modules', 'npm', 'bin'),
  )..createSync(recursive: true);
  File(p.join(binDir.path, 'node')).writeAsStringSync('#!/bin/sh');
  File(p.join(npmBinDir.path, 'npm-cli.js')).writeAsStringSync('');
  File(p.join(npmBinDir.path, 'npx-cli.js')).writeAsStringSync('');
  File(p.join(nodeDirPath, 'lib', 'node_modules', 'npm', 'package.json'))
      .writeAsStringSync(jsonEncode({'name': 'npm', 'version': '10.8.2'}));
  Link(p.join(binDir.path, 'npm'))
      .createSync('../lib/node_modules/npm/bin/npm-cli.js');
  Link(p.join(binDir.path, 'npx'))
      .createSync('../lib/node_modules/npm/bin/npx-cli.js');
  if (includeCorepack) {
    final corepackDist = Directory(
      p.join(nodeDirPath, 'lib', 'node_modules', 'corepack', 'dist'),
    )..createSync(recursive: true);
    File(p.join(corepackDist.path, 'corepack.js')).writeAsStringSync('');
    Link(p.join(binDir.path, 'corepack'))
        .createSync('../lib/node_modules/corepack/dist/corepack.js');
  }
  return nodeDir;
}
