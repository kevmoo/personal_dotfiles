import 'dart:io';

import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

class MockUpkeeper implements Upkeeper {
  @override
  final String id;
  @override
  final String displayName;
  final bool supported;
  final UpkeepStatus statusToReturn;

  MockUpkeeper({
    required this.id,
    required this.displayName,
    this.supported = true,
    required this.statusToReturn,
  });

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<UpkeepStatus> check() async => statusToReturn;

  @override
  Future<UpkeepResult> update({bool verbose = false}) async {
    return UpkeepResult(
      upkeeperId: id,
      displayName: displayName,
      success: true,
      message: 'Mock update succeeded',
    );
  }
}

void main() {
  group('UpkeepRunner Concurrent Execution', () {
    test(
      'Runner filters unsupported upkeepers and checks in parallel',
      () async {
        final mock1 = MockUpkeeper(
          id: 'supported_1',
          displayName: 'Supported 1',
          supported: true,
          statusToReturn: const UpkeepStatus(
            upkeeperId: 'supported_1',
            displayName: 'Supported 1',
            state: UpkeepState.upToDate,
            summary: 'All clear',
          ),
        );

        final mock2 = MockUpkeeper(
          id: 'unsupported_1',
          displayName: 'Unsupported 1',
          supported: false,
          statusToReturn: const UpkeepStatus(
            upkeeperId: 'unsupported_1',
            displayName: 'Unsupported 1',
            state: UpkeepState.skipped,
            summary: 'Skipped',
          ),
        );

        final runner = UpkeepRunner(upkeepers: [mock1, mock2]);
        final statuses = await runner.checkAll();

        check(statuses.length).equals(1);
        check(statuses.first.upkeeperId).equals('supported_1');
        check(statuses.first.state).equals(UpkeepState.upToDate);
      },
    );

    test('Runner filters by targetIds in checkAll', () async {
      final mock1 = MockUpkeeper(
        id: 'brew',
        displayName: 'Brew Subsystem',
        statusToReturn: const UpkeepStatus(
          upkeeperId: 'brew',
          displayName: 'Brew Subsystem',
          state: UpkeepState.upToDate,
          summary: 'All clear',
        ),
      );

      final mock2 = MockUpkeeper(
        id: 'mise',
        displayName: 'Mise Subsystem',
        statusToReturn: const UpkeepStatus(
          upkeeperId: 'mise',
          displayName: 'Mise Subsystem',
          state: UpkeepState.outdated,
          summary: 'Outdated',
        ),
      );

      final runner = UpkeepRunner(upkeepers: [mock1, mock2]);
      final statuses = await runner.checkAll(targetIds: ['brew']);

      check(statuses.length).equals(1);
      check(statuses.first.upkeeperId).equals('brew');
    });

    test(
      'Runner strict exact matching does not select brewfile for target brew',
      () async {
        final mockBrew = MockUpkeeper(
          id: 'brew',
          displayName: 'Brew Subsystem',
          statusToReturn: const UpkeepStatus(
            upkeeperId: 'brew',
            displayName: 'Brew Subsystem',
            state: UpkeepState.upToDate,
            summary: 'All clear',
          ),
        );

        final mockBrewfile = MockUpkeeper(
          id: 'brewfile',
          displayName: 'Brewfile Subsystem',
          statusToReturn: const UpkeepStatus(
            upkeeperId: 'brewfile',
            displayName: 'Brewfile Subsystem',
            state: UpkeepState.upToDate,
            summary: 'All clear',
          ),
        );

        final runner = UpkeepRunner(upkeepers: [mockBrew, mockBrewfile]);
        final statuses = await runner.checkAll(targetIds: ['brew']);

        check(statuses.length).equals(1);
        check(statuses.first.upkeeperId).equals('brew');
      },
    );

    test('Runner executes selected updates', () async {
      final mock1 = MockUpkeeper(
        id: 'sub1',
        displayName: 'Subsystem 1',
        statusToReturn: const UpkeepStatus(
          upkeeperId: 'sub1',
          displayName: 'Subsystem 1',
          state: UpkeepState.outdated,
          summary: 'Outdated',
        ),
      );

      final runner = UpkeepRunner(upkeepers: [mock1]);
      final updateResults = await runner.updateSelected(['sub1']);

      check(updateResults.length).equals(1);
      check(updateResults.first.success).isTrue;
      check(updateResults.first.upkeeperId).equals('sub1');
    });
    test('Runner skips unsupported upkeepers in updateSelected', () async {
      final unsupported = MockUpkeeper(
        id: 'unsupported',
        displayName: 'Unsupported',
        supported: false,
        statusToReturn: const UpkeepStatus(
          upkeeperId: 'unsupported',
          displayName: 'Unsupported',
          state: UpkeepState.outdated,
          summary: 'Outdated',
        ),
      );

      final runner = UpkeepRunner(upkeepers: [unsupported]);
      final updateResults = await runner.updateSelected(['unsupported']);
      check(updateResults).isEmpty;
    });

    test('Runner forwards syncUpstreamSkills to SkillsUpkeeper', () async {
      final tempHome = await Directory.systemTemp.createTemp(
        'runner_skills_test_',
      );
      addTearDown(() => tempHome.delete(recursive: true));
      Directory('${tempHome.path}/.agents/skills').createSync(recursive: true);

      final calls = <List<String>>[];
      final skills = SkillsUpkeeper(
        homeDirOverride: tempHome.path,
        processRunner: (exe, args) async {
          if (exe == 'which' && args.contains('npx')) {
            return ProcessResult(0, 0, '/usr/bin/npx\n', '');
          }
          calls.add([exe, ...args]);
          return ProcessResult(0, 0, '', '');
        },
      );
      final runner = UpkeepRunner(upkeepers: [skills]);

      await runner.updateSelected(['skills']);
      check(calls).isEmpty;

      await runner.updateSelected(['skills'], syncUpstreamSkills: true);
      check(calls).deepEquals([
        ['npx', '--yes', 'skills', 'update', '-g', '-y'],
      ]);
    });

    test('Runner gates JsHygieneUpkeeper cleanup on cleanupJsRepos', () async {
      final tempHome = await Directory.systemTemp.createTemp('runner_js_test_');
      addTearDown(() => tempHome.delete(recursive: true));

      final repoDir = Directory('${tempHome.path}/github/dormant')
        ..createSync(recursive: true);
      final init = await Process.run('git', [
        'init',
        '-q',
      ], workingDirectory: repoDir.path);
      check(init.exitCode).equals(0);
      File('${repoDir.path}/.gitignore').writeAsStringSync('node_modules/\n');
      File('${repoDir.path}/package.json').writeAsStringSync('{}');
      final nmDir = Directory('${repoDir.path}/node_modules')..createSync();
      final old = DateTime.now().subtract(const Duration(days: 90));
      String two(int n) => n.toString().padLeft(2, '0');
      final stamp =
          '${old.year}${two(old.month)}${two(old.day)}${two(old.hour)}${two(old.minute)}';
      await Process.run('touch', ['-t', stamp, nmDir.path]);

      final js = JsHygieneUpkeeper(
        homeDirOverride: () => tempHome.path,
        processRunner: (exe, args) async {
          if (exe == 'which') return ProcessResult(0, 0, '/usr/bin/node\n', '');
          return Process.run(exe, args);
        },
      );
      final runner = UpkeepRunner(upkeepers: [js]);

      // Untargeted Brewfile `--cleanup` must not delete dormant repo node_modules.
      final brewCleanupOnly = await runner.updateSelected([
        'js_hygiene',
      ], cleanup: true);
      check(brewCleanupOnly.single.success).isFalse;
      check(nmDir.existsSync()).isTrue;

      final explicitJsCleanup = await runner.updateSelected([
        'js_hygiene',
      ], cleanupJsRepos: true);
      check(explicitJsCleanup.single.success).isTrue;
      check(nmDir.existsSync()).isFalse;
    });
  });

  group('UpkeepRunner default registry order', () {
    test('dart_install runs before dotfiles in the default registry', () {
      // `updateSelected` runs sequentially in registry order. Dotfiles ship
      // `_kscripts_shim` symlinks that dispatch to `kscripts <subcommand>`;
      // pulling a new shim before refreshing the binary that knows the
      // subcommand leaves that command broken until the next run.
      final ids = UpkeepRunner().upkeepers.map((u) => u.id).toList();
      final dartInstall = ids.indexOf('dart_install');
      final dotfiles = ids.indexOf('dotfiles');
      check(dartInstall).isGreaterThan(-1);
      check(dotfiles).isGreaterThan(-1);
      check(
        because:
            'dart_install must precede dotfiles so shims never outrun kscripts',
        dartInstall,
      ).isLessThan(dotfiles);
    });
  });
}
