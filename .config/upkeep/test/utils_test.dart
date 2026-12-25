import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('utils', () {
    test(
      'extendedPathEnvironment appends standard tool dirs without dupes',
      () {
        final env = extendedPathEnvironment(
          baseEnv: {'PATH': '/usr/bin:/home/linuxbrew/.linuxbrew/bin'},
          homeDir: '/home/tester',
        );
        final entries = env['PATH']!.split(':');
        check(entries.first).equals('/usr/bin');
        check(entries).contains('/home/linuxbrew/.linuxbrew/bin');
        check(entries).contains('/home/tester/.local/bin');
        check(entries).contains('/home/tester/github/flutter/bin');
        check(entries).contains('/opt/homebrew/bin');
        check(
          entries.where((e) => e == '/home/linuxbrew/.linuxbrew/bin').length,
        ).equals(1);
      },
    );

    test('warnDiagnostic writes formatted line to diagnosticSinkOverride', () {
      final lines = <String>[];
      diagnosticSinkOverride = lines.add;
      addTearDown(() => diagnosticSinkOverride = null);

      warnDiagnostic('brew', 'Failed to parse JSON', FormatException('bad'));
      check(lines.length).equals(1);
      check(lines.single).contains('[brew] Failed to parse JSON');
      check(lines.single).contains('FormatException');
    });
  });
}
