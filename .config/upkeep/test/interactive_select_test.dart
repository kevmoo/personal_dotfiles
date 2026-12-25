import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('InteractiveSelect', () {
    const outdated = [
      UpkeepStatus(
        upkeeperId: 'mise',
        displayName: 'Mise Tool Versions',
        state: UpkeepState.outdated,
        summary: '1 outdated',
      ),
    ];

    test('returns empty list on non-interactive stdin', () {
      final selected = InteractiveSelect.promptSelection(
        outdated,
        hasTerminalOverride: false,
      );
      check(selected).isEmpty;
    });

    test('returns empty list on EOF (null input)', () {
      final selected = InteractiveSelect.promptSelection(
        outdated,
        hasTerminalOverride: true,
        inputReader: () => null,
      );
      check(selected).isEmpty;
    });

    test('selects all outdated when user enters a or empty line', () {
      check(
        InteractiveSelect.promptSelection(
          outdated,
          hasTerminalOverride: true,
          inputReader: () => 'a',
        ),
      ).deepEquals(['mise']);
      check(
        InteractiveSelect.promptSelection(
          outdated,
          hasTerminalOverride: true,
          inputReader: () => '',
        ),
      ).deepEquals(['mise']);
    });
  });
}
