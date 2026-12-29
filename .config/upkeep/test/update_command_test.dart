import 'package:args/command_runner.dart';
import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('UpdateCommand --cleanup validation', () {
    CommandRunner<int> makeRunner() =>
        CommandRunner<int>('upkeep', '')..addCommand(UpdateCommand());

    test('throws UsageException when --cleanup has no target', () async {
      await check(makeRunner().run(['update', '--cleanup']))
          .throws<UsageException>(
            .it()
              ..has(
                'message',
                (u) => u.message,
              ).contains('"brewfile" or "js_hygiene"'),
          );
    });

    test(
      'throws UsageException when --cleanup targets only another upkeeper',
      () async {
        await check(makeRunner().run(['update', 'brew', '--cleanup']))
            .throws<UsageException>(
              .it()
                ..has(
                  'message',
                  (u) => u.message,
                ).contains('"brewfile" or "js_hygiene"'),
            );
      },
    );
  });
}
