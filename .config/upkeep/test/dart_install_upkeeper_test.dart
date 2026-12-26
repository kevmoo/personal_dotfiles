import 'dart:io';

import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('DartInstallUpkeeper', () {
    late Directory tempInstallDir;

    setUp(() async {
      tempInstallDir = await Directory.systemTemp.createTemp(
        'dart_install_test_',
      );
    });

    tearDown(() async {
      if (tempInstallDir.existsSync()) {
        await tempInstallDir.delete(recursive: true);
      }
    });

    test('isSupported returns true when app-bundles exists', () async {
      final bundlesDir = Directory('${tempInstallDir.path}/app-bundles');
      bundlesDir.createSync(recursive: true);

      final upkeeper = DartInstallUpkeeper(installDirOverride: tempInstallDir);

      check(await upkeeper.isSupported()).isTrue;
    });

    test('isSupported returns false when app-bundles does not exist', () async {
      final upkeeper = DartInstallUpkeeper(installDirOverride: tempInstallDir);

      check(await upkeeper.isSupported()).isFalse;
    });

    test('check detects up to date hosted packages', () async {
      final hostedDir = Directory(
        '${tempInstallDir.path}/app-bundles/dhttpd/hosted/4.3.0',
      );
      hostedDir.createSync(recursive: true);

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        versionFetcher: (pkg) async => '4.3.0',
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).contains('1 tool(s) up to date (dhttpd)');
    });

    test('check detects outdated hosted packages', () async {
      final hostedDir = Directory(
        '${tempInstallDir.path}/app-bundles/dhttpd/hosted/4.3.0',
      );
      hostedDir.createSync(recursive: true);

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        versionFetcher: (pkg) async => '4.4.0',
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).equals('1 tool(s) outdated (dhttpd)');
      check(status.details).contains('  • dhttpd: 4.3.0 -> 4.4.0');
    });

    test(
      'check does not mark newer or prerelease hosted packages as outdated',
      () async {
        Directory(
          '${tempInstallDir.path}/app-bundles/dhttpd/hosted/4.4.0-dev.1',
        ).createSync(recursive: true);
        Directory('${tempInstallDir.path}/app-bundles/other_tool/hosted/5.0.0')
            .createSync(recursive: true);

        final upkeeper = DartInstallUpkeeper(
          installDirOverride: tempInstallDir,
          versionFetcher: (pkg) async => '4.3.0',
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
      },
    );

    test('check falls back to string inequality when hosted version is unparseable', () async {
      Directory('${tempInstallDir.path}/app-bundles/dhttpd/hosted/4.3.0')
          .createSync(recursive: true);

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        versionFetcher: (pkg) async => 'not-a-semver',
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.details).contains('  • dhttpd: 4.3.0 -> not-a-semver');
    });

    test('check detects outdated git packages', () async {
      final gitDir = Directory(
        '${tempInstallDir.path}/app-bundles/kevmoo_scripts/git/b798a52a0d713b5369d02ee30600482826481146',
      );
      gitDir.createSync(recursive: true);

      final pubspecLock = File('${gitDir.path}/pubspec.lock');
      pubspecLock.writeAsStringSync('''
packages:
  kevmoo_scripts:
    description:
      url: "https://github.com/kevmoo/scripts.dart.git"
''');

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          if (executable == 'git' && args.contains('ls-remote')) {
            return ProcessResult(
              0,
              0,
              'ed6acf3d2e2482d0f750b97df8ddc00196a244fc\tHEAD',
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).equals('1 tool(s) outdated (kevmoo_scripts)');
      check(status.details)
          .contains('  • kevmoo_scripts (git): b798a52 -> ed6acf3');
    });

    test('check only inspects the newest git SHA directory when multiple exist', () async {
      Directory(
        '${tempInstallDir.path}/app-bundles/kevmoo_scripts/git/1111111111111111111111111111111111111111',
      ).createSync(recursive: true);

      final newGitDir = Directory(
        '${tempInstallDir.path}/app-bundles/kevmoo_scripts/git/2222222222222222222222222222222222222222',
      )..createSync(recursive: true);

      final pubspecLock = File('${newGitDir.path}/pubspec.lock');
      pubspecLock.writeAsStringSync('''
packages:
  kevmoo_scripts:
    description:
      url: "https://github.com/kevmoo/scripts.dart.git"
''');

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          if (executable == 'git' && args.contains('ls-remote')) {
            return ProcessResult(
              0,
              0,
              '2222222222222222222222222222222222222222\tHEAD',
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).equals('1 tool(s) up to date (kevmoo_scripts)');
    });

    test('check detects outdated local path packages', () async {
      final localDir = Directory(
        '${tempInstallDir.path}/app-bundles/my_tool/local',
      )..createSync(recursive: true);
      Directory('${localDir.path}/bundle').createSync(recursive: true);

      final sourceRepo = Directory('${tempInstallDir.path}/source_repo')
        ..createSync(recursive: true);
      File('${sourceRepo.path}/pubspec.yaml')
          .writeAsStringSync('name: my_tool\n');

      final pubspecLock = File('${localDir.path}/pubspec.lock');
      pubspecLock.writeAsStringSync('''
packages:
  my_tool:
    description:
      path: "${sourceRepo.path}"
''');

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          if (executable == 'git' && args.contains('log')) {
            // Return a commit epoch in the future (newer than bundle mtime)
            final futureEpoch =
                DateTime.now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch ~/
                1000;
            return ProcessResult(0, 0, '$futureEpoch abcdef1\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).equals('1 tool(s) outdated (my_tool)');
      check(
        status.details,
      ).contains('  • my_tool (local): built earlier -> newer commit abcdef1');
    });

    test('check falls back to bare ~/.dotfiles repo when git -C fails for local package', () async {
      final localDir = Directory(
        '${tempInstallDir.path}/app-bundles/upkeep/local',
      )..createSync(recursive: true);
      Directory('${localDir.path}/bundle').createSync(recursive: true);

      final sourceRepo = Directory('${tempInstallDir.path}/upkeep_repo')
        ..createSync(recursive: true);
      File('${sourceRepo.path}/pubspec.yaml')
          .writeAsStringSync('name: upkeep\n');

      File('${localDir.path}/pubspec.lock').writeAsStringSync('''
packages:
  upkeep:
    description:
      path: "${sourceRepo.path}"
''');

      final executedArgs = <List<String>>[];
      final home = Platform.environment['HOME'] ?? '';
      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          executedArgs.add([executable, ...args]);
          if (executable == 'git' && args.contains('-C')) {
            return ProcessResult(0, 128, '', 'fatal: not a git repository');
          }
          if (executable == 'git' &&
              args.contains('--git-dir=$home/.dotfiles') &&
              args.contains('log')) {
            final futureEpoch =
                DateTime.now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch ~/
                1000;
            return ProcessResult(0, 0, '$futureEpoch 9876543\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).equals('1 tool(s) outdated (upkeep)');
      check(
        status.details,
      ).contains('  • upkeep (local): built earlier -> newer commit 9876543');
      check(
        executedArgs.any(
          (cmd) =>
              cmd.contains('--git-dir=$home/.dotfiles') &&
              cmd.contains('--work-tree=$home') &&
              cmd.contains('log') &&
              cmd.last == sourceRepo.path,
        ),
      ).isTrue;
    });

    test('check detects uncommitted local changes via status --porcelain in bare ~/.dotfiles repo', () async {
      final localDir = Directory(
        '${tempInstallDir.path}/app-bundles/upkeep/local',
      )..createSync(recursive: true);
      Directory('${localDir.path}/bundle').createSync(recursive: true);

      final sourceRepo = Directory('${tempInstallDir.path}/upkeep_repo')
        ..createSync(recursive: true);
      File('${sourceRepo.path}/pubspec.yaml')
          .writeAsStringSync('name: upkeep\n');

      File('${localDir.path}/pubspec.lock').writeAsStringSync('''
packages:
  upkeep:
    description:
      path: "${sourceRepo.path}"
''');

      final home = Platform.environment['HOME'] ?? '';
      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          if (executable == 'git' && args.contains('-C')) {
            return ProcessResult(0, 128, '', 'fatal: not a git repository');
          }
          if (executable == 'git' &&
              args.contains('--git-dir=$home/.dotfiles') &&
              args.contains('log')) {
            return ProcessResult(0, 0, '1000 1234567\n', '');
          }
          if (executable == 'git' &&
              args.contains('--git-dir=$home/.dotfiles') &&
              args.contains('status')) {
            return ProcessResult(
              0,
              0,
              ' M .config/upkeep/lib/upkeep.dart\n',
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.details)
          .contains('  • upkeep (local): built earlier -> uncommitted changes');
    });

    test('update executes dart install for outdated hosted packages', () async {
      final hostedDir = Directory(
        '${tempInstallDir.path}/app-bundles/dhttpd/hosted/4.3.0',
      );
      hostedDir.createSync(recursive: true);

      final executedArgs = <List<String>>[];
      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        versionFetcher: (pkg) async => '4.4.0',
        processRunner: (executable, args) async {
          executedArgs.add([executable, ...args]);
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(result.message)
          .contains('Successfully updated 1 Dart tool(s): dhttpd');

      check(
        executedArgs.any(
          (cmd) =>
              cmd.length == 3 &&
              cmd[0] == 'dart' &&
              cmd[1] == 'install' &&
              cmd[2] == 'dhttpd',
        ),
      ).isTrue;
    });

    test('update preserves path for monorepo git packages', () async {
      final gitDir = Directory(
        '${tempInstallDir.path}/app-bundles/cli_readme/git/1111111111111111111111111111111111111111',
      )..createSync(recursive: true);

      File('${gitDir.path}/pubspec.lock').writeAsStringSync('''
packages:
  cli_readme:
    description:
      path: "packages/cli_readme"
      url: "https://github.com/kevmoo/analytica.dart"
''');

      final executedArgs = <List<String>>[];
      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        processRunner: (executable, args) async {
          executedArgs.add([executable, ...args]);
          if (executable == 'git' && args.contains('ls-remote')) {
            return ProcessResult(
              0,
              0,
              '2222222222222222222222222222222222222222\tHEAD',
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(
        executedArgs.any(
          (cmd) =>
              cmd.length == 3 &&
              cmd[0] == 'dart' &&
              cmd[1] == 'install' &&
              cmd[2] == 'cli_readme@{git: {url: https://github.com/kevmoo/analytica.dart, path: packages/cli_readme}}',
        ),
      ).isTrue;
    });

    test('update reports failure when dart install fails', () async {
      Directory('${tempInstallDir.path}/app-bundles/failing_pkg/hosted/1.0.0')
          .createSync(recursive: true);

      final upkeeper = DartInstallUpkeeper(
        installDirOverride: tempInstallDir,
        versionFetcher: (pkg) async => '2.0.0',
        processRunner: (executable, args) async {
          if (executable == 'dart' && args.contains('failing_pkg')) {
            return ProcessResult(1, 1, '', 'Compilation failed: syntax error');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await upkeeper.update();
      check(result.success).isFalse;
      check(result.message).contains(
        'Failed to upgrade some Dart tools: failing_pkg: Compilation failed',
      );
      check(result.errorMessage)
          .isNotNull()
          .contains('failing_pkg: Compilation failed: syntax error');
    });
  });
}
