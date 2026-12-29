import 'dart:io';

import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('BrewfileUpkeeper', () {
    late Directory tempHome;
    late File sharedBrewfile;
    late File macBrewfile;

    setUp(() async {
      tempHome = await Directory.systemTemp.createTemp('brewfile_test_');
      final brewDir = Directory('${tempHome.path}/.config/brew')
        ..createSync(recursive: true);
      sharedBrewfile = File('${brewDir.path}/Brewfile.shared')
        ..writeAsStringSync('brew "bat"\n');
      macBrewfile = File('${brewDir.path}/Brewfile.mac')
        ..writeAsStringSync('cask "vscodium"\n');
    });

    tearDown(() async {
      if (tempHome.existsSync()) {
        await tempHome.delete(recursive: true);
      }
    });

    test(
      'check returns needsTriage when only unmanaged packages exist',
      () async {
        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: true,
          homeDirOverride: () => tempHome.path,
          processRunner: _fakeBrewRunner(
            leaves: ['bat', 'ffmpeg'],
            formulae: ['bat', 'ffmpeg'],
            casks: ['vscodium'],
          ),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.needsTriage);
        check(status.isOutdated).isFalse;
        check(status.isNeedsTriage).isTrue;
        check(status.summary).equals('1 unmanaged in Brewfile');
        check(status.actionHint).equals('upkeep triage');
        check(status.details).deepEquals(['Unmanaged formula: ffmpeg']);
      },
    );

    test(
      'check returns outdated when missing packages exist alongside unmanaged',
      () async {
        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: true,
          homeDirOverride: () => tempHome.path,
          processRunner: _fakeBrewRunner(
            leaves: ['ffmpeg'],
            formulae: ['ffmpeg'],
            casks: ['vscodium'],
          ),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.outdated);
        check(status.summary)
            .equals('1 missing from Brewfile, 1 unmanaged in Brewfile');
        check(status.actionHint).equals('upkeep triage');
        check(status.details)
            .deepEquals(['Missing formula: bat', 'Unmanaged formula: ffmpeg']);
      },
    );

    test(
      'triageInteractive supports remove, mac, shared, and do nothing',
      () async {
        final invoked = <String>[];
        final inputs = <String>['r', 'm', 's', 'd'];
        var inputIndex = 0;
        final output = StringBuffer();

        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: true,
          homeDirOverride: () => tempHome.path,
          inputReader: () => inputs[inputIndex++],
          outputWriter: output.write,
          processRunner: (executable, args) async {
            invoked.add('$executable ${args.join(' ')}');
            if (args.length == 2 &&
                args.first == 'leaves' &&
                args.last == '--installed-on-request') {
              return ProcessResult(0, 0, 'bat\nffmpeg\nhtop\njq\ntree\n', '');
            }
            if (args.contains('--formula')) {
              return ProcessResult(0, 0, 'bat\nffmpeg\nhtop\njq\ntree\n', '');
            }
            if (args.contains('--cask')) {
              return ProcessResult(0, 0, 'vscodium\n', '');
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        await upkeeper.triageInteractive();

        // (a) 'r' -> brew uninstall ffmpeg
        check(invoked).contains('brew uninstall ffmpeg');
        check(output.toString()).contains("Removed 'ffmpeg'");

        // (b) 'm' -> added htop to Brewfile.mac
        check(macBrewfile.readAsStringSync()).contains('brew "htop"\n');

        // (c) 's' -> added jq to Brewfile.shared
        check(sharedBrewfile.readAsStringSync()).contains('brew "jq"\n');

        // (d) 'd' -> skipped tree
        check(output.toString()).contains("Skipped 'tree'");
        check(sharedBrewfile.readAsStringSync()).not(.it()..contains('tree'));
        check(macBrewfile.readAsStringSync()).not(.it()..contains('tree'));
      },
    );

    test('check audits missing and unmanaged flatpaks on Linux', () async {
      File('${tempHome.path}/.config/brew/Brewfile.linux').writeAsStringSync(
        'flatpak "com.google.Chrome"\n'
        'flatpak "org.mozilla.firefox"\n',
      );

      final upkeeper = BrewfileUpkeeper(
        isCloudtopOverride: false,
        isMacOSOverride: false,
        homeDirOverride: () => tempHome.path,
        processRunner: _fakeBrewRunner(
          leaves: ['bat'],
          formulae: ['bat'],
          casks: [],
          flatpaks: ['org.mozilla.firefox', 'com.rtosta.zapzap'],
        ),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary)
          .equals('1 missing from Brewfile, 1 unmanaged in Brewfile');
      check(status.actionHint).equals('upkeep triage');
      check(status.details).deepEquals([
        'Missing flatpak: com.google.Chrome',
        'Unmanaged flatpak: com.rtosta.zapzap',
      ]);
    });

    test(
      'check skips flatpak audit on Linux when flatpak CLI is unavailable',
      () async {
        File('${tempHome.path}/.config/brew/Brewfile.linux')
            .writeAsStringSync('flatpak "com.google.Chrome"\n');

        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: false,
          homeDirOverride: () => tempHome.path,
          processRunner: _fakeBrewRunner(
            leaves: ['bat'],
            formulae: ['bat'],
            casks: [],
            flatpaks: null,
          ),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
      },
    );

    test(
      'triageInteractive supports flatpak remove, linux add, and install',
      () async {
        final linuxBrewfile = File(
          '${tempHome.path}/.config/brew/Brewfile.linux',
        )..writeAsStringSync('flatpak "com.google.Chrome"\n');

        final invoked = <String>[];
        final inputs = <String>['r', 'l', 'i'];
        var inputIndex = 0;
        final output = StringBuffer();

        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: false,
          homeDirOverride: () => tempHome.path,
          inputReader: () => inputs[inputIndex++],
          outputWriter: output.write,
          processRunner: (executable, args) async {
            invoked.add('$executable ${args.join(' ')}');
            if (executable == 'flatpak' && args.first == 'list') {
              return ProcessResult(
                0,
                0,
                'com.rtosta.zapzap\norg.signal.Signal\n',
                '',
              );
            }
            if (executable == 'brew' &&
                args.length == 2 &&
                args.first == 'leaves' &&
                args.last == '--installed-on-request') {
              return ProcessResult(0, 0, 'bat\n', '');
            }
            if (executable == 'brew' && args.contains('--formula')) {
              return ProcessResult(0, 0, 'bat\n', '');
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        await upkeeper.triageInteractive();

        check(invoked).contains('flatpak uninstall -y com.rtosta.zapzap');
        check(linuxBrewfile.readAsStringSync())
            .contains('flatpak "org.signal.Signal"\n');
        check(invoked).contains('flatpak install -y flathub com.google.Chrome');
      },
    );

    test('triageInteractive removes missing Brewfile lines with comments or options', () async {
      sharedBrewfile.writeAsStringSync(
        'brew "bat"          # Cat clone\n'
        'brew "bat-extras"   # Keep prefix-similar entry\n'
        '# brew "bat"        # Keep commented line\n'
        'brew "dart-lang/dart/dart@3.12.2", trusted: true # Dart SDK\n',
      );
      final inputs = <String>['r', 'r'];
      var inputIndex = 0;
      final output = StringBuffer();

      final upkeeper = BrewfileUpkeeper(
        isCloudtopOverride: false,
        isMacOSOverride: true,
        homeDirOverride: () => tempHome.path,
        inputReader: () => inputs[inputIndex++],
        outputWriter: output.write,
        processRunner: _fakeBrewRunner(
          leaves: ['bat-extras'],
          formulae: ['bat-extras'],
          casks: ['vscodium'],
        ),
      );

      await upkeeper.triageInteractive();

      check(sharedBrewfile.readAsStringSync()).equals(
        'brew "bat-extras"   # Keep prefix-similar entry\n'
        '# brew "bat"        # Keep commented line\n',
      );
      check(output.toString()).contains("Removed 'bat' from Brewfile");
      check(output.toString())
          .contains("Removed 'dart-lang/dart/dart@3.12.2' from Brewfile");
    });

    test(
      'update with cleanup uses explicit allowlist on Linux and prints output',
      () async {
        final invoked = <(String, List<String>)>[];
        final output = StringBuffer();

        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: false,
          homeDirOverride: () => tempHome.path,
          outputWriter: output.write,
          processRunner: (executable, args) async {
            invoked.add((executable, args));
            if (args.length >= 2 && args[1] == 'cleanup') {
              return ProcessResult(
                0,
                0,
                'Uninstalled 1 formula: sem-cli\n',
                '',
              );
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        final result = await upkeeper.update(cleanup: true);
        check(result.success).isTrue;
        check(invoked.length).equals(2);
        check(invoked[0].$2).not(.it()..contains('--force-cleanup'));
        final cleanupArgs = invoked[1].$2;
        check(cleanupArgs).contains('cleanup');
        check(cleanupArgs).contains('--force');
        check(cleanupArgs).contains('--formula');
        check(cleanupArgs).contains('--cask');
        check(cleanupArgs).contains('--tap');
        check(cleanupArgs).contains('--flatpak');
        check(cleanupArgs).not(.it()..contains('--no-vscode'));
        check(output.toString()).contains('Uninstalled 1 formula: sem-cli');
      },
    );

    test('update with cleanup omits --flatpak on macOS', () async {
      final invoked = <(String, List<String>)>[];
      final upkeeper = BrewfileUpkeeper(
        isCloudtopOverride: false,
        isMacOSOverride: true,
        homeDirOverride: () => tempHome.path,
        processRunner: (executable, args) async {
          invoked.add((executable, args));
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await upkeeper.update(cleanup: true);
      check(result.success).isTrue;
      final cleanupArgs = invoked[1].$2;
      check(cleanupArgs).contains('--formula');
      check(cleanupArgs).contains('--cask');
      check(cleanupArgs).contains('--tap');
      check(cleanupArgs).not(.it()..contains('--flatpak'));
      check(cleanupArgs).not(.it()..contains('--no-vscode'));
    });

    test(
      'update with cleanup refuses to run when Brewfiles are empty or missing',
      () async {
        sharedBrewfile.deleteSync();
        macBrewfile.deleteSync();
        final invoked = <String>[];

        final upkeeper = BrewfileUpkeeper(
          isCloudtopOverride: false,
          isMacOSOverride: true,
          homeDirOverride: () => tempHome.path,
          processRunner: (executable, args) async {
            invoked.add('$executable ${args.join(' ')}');
            return ProcessResult(0, 0, '', '');
          },
        );

        final result = await upkeeper.update(cleanup: true);
        check(result.success).isFalse;
        check(result.message).contains('empty or missing Brewfiles');
        check(invoked).isEmpty;
      },
    );
  });
}

ProcessRunner _fakeBrewRunner({
  required List<String> leaves,
  required List<String> formulae,
  required List<String> casks,
  List<String>? flatpaks,
}) {
  return (executable, args) async {
    if (executable == 'flatpak') {
      if (flatpaks == null) {
        return ProcessResult(0, 127, '', 'flatpak: not found');
      }
      return ProcessResult(0, 0, '${flatpaks.join('\n')}\n', '');
    }
    if (args.length == 2 &&
        args.first == 'leaves' &&
        args.last == '--installed-on-request') {
      return ProcessResult(0, 0, '${leaves.join('\n')}\n', '');
    }
    if (args.contains('--formula')) {
      return ProcessResult(0, 0, '${formulae.join('\n')}\n', '');
    }
    if (args.contains('--cask')) {
      return ProcessResult(0, 0, '${casks.join('\n')}\n', '');
    }
    return ProcessResult(0, 0, '', '');
  };
}
