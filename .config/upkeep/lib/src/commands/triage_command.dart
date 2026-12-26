import 'package:args/command_runner.dart';

import '../upkeepers/brewfile_upkeeper.dart';

class TriageCommand extends Command<int> {
  @override
  final String name = 'triage';

  @override
  final String description =
      'Interactively triage Brewfile discrepancies (unmanaged or missing packages).';

  @override
  Future<int> run() async {
    final brewfileUpkeeper = BrewfileUpkeeper();
    if (!await brewfileUpkeeper.isSupported()) {
      print('Homebrew Brewfile triage is not supported on this host.');
      return 0;
    }
    await brewfileUpkeeper.triageInteractive();
    return 0;
  }
}
