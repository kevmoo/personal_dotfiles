import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('FlutterRepoUpkeeper', () {
    late Directory tempDir;
    late Directory flutterDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('flutter_upkeeper_test_');
      flutterDir = Directory(p.join(tempDir.path, 'github', 'flutter'));
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('isSupported is false when no .git exists', () async {
      final upkeeper = FlutterRepoUpkeeper(overrideFlutterDir: flutterDir);
      check(await upkeeper.isSupported()).isFalse;
    });

    test('isSupported is true when .git exists', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final upkeeper = FlutterRepoUpkeeper(overrideFlutterDir: flutterDir);
      check(await upkeeper.isSupported()).isTrue;
    });

    test('check returns outdated when branch is not master or main', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(branch: 'HEAD'),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('Not on master/main branch');
    });

    test('check returns outdated when commits behind > 0', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final fourDaysAgoSecs =
          DateTime.now()
              .subtract(const Duration(days: 4))
              .millisecondsSinceEpoch ~/
          1000;

      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(
          commitsBehind: 5,
          headEpochSecs: fourDaysAgoSecs,
        ),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('5 commits behind origin/master');
      check(status.summary).contains('4 days old');
    });

    test('check returns upToDate with detail when 0 commits behind and HEAD > 72 hours old', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final fiveDaysAgoSecs =
          DateTime.now()
              .subtract(const Duration(days: 5))
              .millisecondsSinceEpoch ~/
          1000;

      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(
          commitsBehind: 0,
          headEpochSecs: fiveDaysAgoSecs,
        ),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).contains('Up to date on master');
      check(status.summary).contains('0 commits behind');
      check(status.details.any((d) => d.contains('5 days old'))).isTrue;
    });

    test(
      'check logs diagnostic warning and adds detail when git fetch fails',
      () async {
        Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
        final warnings = <String>[];
        diagnosticSinkOverride = warnings.add;
        addTearDown(() => diagnosticSinkOverride = null);

        final twoHoursAgoSecs =
            DateTime.now()
                .subtract(const Duration(hours: 2))
                .millisecondsSinceEpoch ~/
            1000;

        final upkeeper = FlutterRepoUpkeeper(
          overrideFlutterDir: flutterDir,
          processRunner: _fakeFlutterProcessRunner(
            fetchExit: 128,
            fetchStderr: 'fatal: could not read from remote',
            commitsBehind: 0,
            headEpochSecs: twoHoursAgoSecs,
          ),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
        check(warnings).isNotEmpty;
        check(warnings.single).contains('git fetch origin master failed');
        check(warnings.single).contains('could not read from remote');
        check(status.details.any((d) => d.contains('git fetch failed'))).isTrue;
      },
    );

    test(
      'check returns upToDate when 0 commits behind and HEAD is < 72 hours old',
      () async {
        Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
        final twoHoursAgoSecs =
            DateTime.now()
                .subtract(const Duration(hours: 2))
                .millisecondsSinceEpoch ~/
            1000;

        final upkeeper = FlutterRepoUpkeeper(
          overrideFlutterDir: flutterDir,
          processRunner: _fakeFlutterProcessRunner(
            commitsBehind: 0,
            headEpochSecs: twoHoursAgoSecs,
          ),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
        check(status.summary).contains('Up to date on master');
        check(status.summary).contains('0 commits behind');
      },
    );

    test('update fails when working tree has uncommitted changes', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(
          statusStdout: ' M lib/main.dart\n',
        ),
      );

      final result = await upkeeper.update();
      check(result.success).isFalse;
      check(result.message).contains('uncommitted local changes exist');
    });

    test('update performs checkout, pull, and doctor when clean', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final commands = <String>[];
      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(commands: commands),
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(result.message).contains('and ran flutter doctor');
      check(commands)
          .contains('git -C ${flutterDir.path} pull --ff-only origin master');
      final expectedDoctorBin = p.join(
        flutterDir.path,
        'bin',
        Platform.isWindows ? 'flutter.bat' : 'flutter',
      );
      check(commands).contains('$expectedDoctorBin doctor');
    });

    test('update succeeds with warning when pull succeeds but flutter doctor fails', () async {
      Directory(p.join(flutterDir.path, '.git')).createSync(recursive: true);
      final warnings = <String>[];
      diagnosticSinkOverride = warnings.add;
      addTearDown(() => diagnosticSinkOverride = null);

      final upkeeper = FlutterRepoUpkeeper(
        overrideFlutterDir: flutterDir,
        processRunner: _fakeFlutterProcessRunner(
          doctorExit: 1,
          doctorStderr: 'doctor tool failure',
        ),
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(result.errorMessage).isNull;
      check(result.message)
          .contains('Updated Flutter repository on branch master');
      check(result.message).contains('flutter doctor exited with code 1');
      check(warnings).isNotEmpty;
      check(warnings.single).contains('doctor tool failure');
    });
  });
}

FlutterRepoProcessRunner _fakeFlutterProcessRunner({
  List<String>? commands,
  String branch = 'master',
  int fetchExit = 0,
  String fetchStderr = '',
  int commitsBehind = 0,
  int headEpochSecs = 0,
  String statusStdout = '',
  int doctorExit = 0,
  String doctorStderr = '',
}) {
  return (executable, args) async {
    commands?.add('$executable ${args.join(' ')}');
    if (args.contains('fetch')) {
      return ProcessResult(0, fetchExit, '', fetchStderr);
    }
    if (args.contains('status')) return ProcessResult(0, 0, statusStdout, '');
    if (args.contains('rev-parse')) return ProcessResult(0, 0, '$branch\n', '');
    if (args.contains('rev-list')) {
      return ProcessResult(0, 0, '$commitsBehind\n', '');
    }
    if (args.contains('log')) {
      return ProcessResult(0, 0, '$headEpochSecs\n', '');
    }
    if (args.contains('doctor')) {
      return ProcessResult(0, doctorExit, '', doctorStderr);
    }
    return ProcessResult(0, 0, '', '');
  };
}
