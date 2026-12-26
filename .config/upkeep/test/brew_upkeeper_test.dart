import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('BrewUpkeeper orphaned lib/node_modules check', () {
    late Directory tempRoot;
    late Directory brewPrefix;
    late Directory homeDir;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('brew_upkeep_test_');
      brewPrefix = Directory(p.join(tempRoot.path, 'homebrew'))..createSync();
      homeDir = Directory(p.join(tempRoot.path, 'home'))..createSync();
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('flags orphaned lib/node_modules as needsTriage when Homebrew has no node', () async {
      Directory(p.join(brewPrefix.path, 'lib', 'node_modules', 'genkit-cli'))
          .createSync(recursive: true);
      Directory(p.join(brewPrefix.path, 'lib', 'node_modules', 'npm'))
          .createSync(recursive: true);

      final upkeeper = BrewUpkeeper(
        isCloudtopOverride: false,
        homeDirOverride: () => homeDir.path,
        brewPrefixOverride: () => brewPrefix.path,
        processRunner: (exe, args) async => switch (args) {
          ['outdated', '--json'] => ProcessResult(
            0,
            0,
            jsonEncode({
              'formulae': const <Object>[],
              'casks': const <Object>[],
            }),
            '',
          ),
          ['list', '--formula'] => ProcessResult(0, 0, 'git\nripgrep\n', ''),
          _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.needsTriage);
      check(status.summary).contains('orphaned lib/node_modules (2)');
      check(status.actionHint).isNotNull().contains('lib/node_modules');
      check(status.details).any(.it()..contains('genkit-cli'));
      check(status.details).any(.it()..contains('npm'));
    });

    test('does not flag lib/node_modules when Homebrew manages node', () async {
      Directory(p.join(brewPrefix.path, 'lib', 'node_modules', 'npm'))
          .createSync(recursive: true);

      final upkeeper = BrewUpkeeper(
        isCloudtopOverride: false,
        homeDirOverride: () => homeDir.path,
        brewPrefixOverride: () => brewPrefix.path,
        processRunner: (exe, args) async => switch (args) {
          ['outdated', '--json'] => ProcessResult(
            0,
            0,
            jsonEncode({
              'formulae': const <Object>[],
              'casks': const <Object>[],
            }),
            '',
          ),
          ['list', '--formula'] => ProcessResult(0, 0, 'git\nnode@24\n', ''),
          _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
    });

    test('keeps state outdated when both outdated formulae and orphaned node_modules exist', () async {
      Directory(p.join(brewPrefix.path, 'lib', 'node_modules', 'genkit-cli'))
          .createSync(recursive: true);
      File(p.join(homeDir.path, '.config', 'brew', 'Brewfile.shared'))
        ..createSync(recursive: true)
        ..writeAsStringSync('brew "llvm"\n');

      final upkeeper = BrewUpkeeper(
        isCloudtopOverride: false,
        homeDirOverride: () => homeDir.path,
        brewPrefixOverride: () => brewPrefix.path,
        processRunner: (exe, args) async => switch (args) {
          ['outdated', '--json'] => ProcessResult(
            0,
            0,
            jsonEncode({
              'formulae': [
                {
                  'name': 'llvm',
                  'installed_versions': ['23.1.7'],
                  'current_version': '23.1.8',
                },
              ],
              'casks': const <Object>[],
            }),
            '',
          ),
          ['list', '--formula'] => ProcessResult(0, 0, 'llvm\n', ''),
          _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('1 Brewfile outdated');
      check(status.summary).contains('orphaned lib/node_modules (1)');
      check(status.actionHint).isNotNull().contains('lib/node_modules');
    });

    test(
      'returns error state when brew outdated --json exits non-zero',
      () async {
        final upkeeper = BrewUpkeeper(
          isCloudtopOverride: false,
          homeDirOverride: () => homeDir.path,
          brewPrefixOverride: () => brewPrefix.path,
          processRunner: (exe, args) async => switch (args) {
            ['outdated', '--json'] => ProcessResult(
              0,
              1,
              '',
              'Error: Failed to query outdated formulae',
            ),
            _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
          },
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.error);
        check(status.summary).contains('exit 1');
        check(status.errorMessage)
            .isNotNull()
            .contains('Failed to query outdated formulae');
      },
    );
  });
}
