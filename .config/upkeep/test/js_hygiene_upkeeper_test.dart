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
  });
}

Future<void> _setOldMtime(String path) async {
  final old = DateTime.now().subtract(const Duration(days: 90));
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
