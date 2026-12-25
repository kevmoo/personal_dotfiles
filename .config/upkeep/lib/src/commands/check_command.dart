import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';

import '../models.dart';
import '../runner.dart';
import '../ui/table_formatter.dart';
import '../upkeepers/brewfile_upkeeper.dart';

class CheckCommand extends Command<int> {
  @override
  final String name = 'check';

  @override
  final String description =
      'Perform a non-destructive status check across upkeepers.';

  CheckCommand() {
    argParser
      ..addMultiOption(
        'keeper',
        abbr: 'k',
        splitCommas: true,
        help: 'Target specific upkeeper(s) by ID',
      )
      ..addFlag('json', negatable: false, help: 'Output status report as JSON')
      ..addFlag(
        'interactive',
        abbr: 'i',
        negatable: false,
        help: 'Interactively triage Brewfile discrepancies',
      );
  }

  @override
  Future<int> run() async {
    final keepers = argResults!['keeper'] as List<String>;
    final positionals = argResults!.rest;
    final targets = [...keepers, ...positionals];

    final isJson = argResults!['json'] as bool;

    final upkeepRunner = UpkeepRunner();
    if (!isJson) {
      print(
        '🔄 Checking system status across enabled upkeepers in parallel...',
      );
    }

    final statuses = await upkeepRunner.checkAll(targetIds: targets);

    if (statuses.isEmpty && targets.isNotEmpty) {
      throw UsageException(
        'No matching upkeepers found for targets: ${targets.join(', ')}',
        usage,
      );
    }

    if (isJson) {
      final payload = {
        'version': '0.1.0',
        'hostname': Platform.localHostname,
        'platform': Platform.operatingSystem,
        'upkeepers': statuses.map((s) => s.toJson()).toList(),
      };
      print(const JsonEncoder.withIndent('  ').convert(payload));
      return 0;
    }

    print(TableFormatter.formatStatusTable(statuses));

    final isInteractive = argResults!['interactive'] as bool;

    if (isInteractive) {
      final brewfileUpkeeper = BrewfileUpkeeper();
      if (!await brewfileUpkeeper.isSupported()) {
        print('Homebrew Brewfile triage is not supported on this host.');
        return 0;
      }
      await brewfileUpkeeper.triageInteractive();
      return 0;
    }

    _printSummaryFooter(statuses);
    return 0;
  }

  void _printSummaryFooter(List<UpkeepStatus> statuses) {
    final outdated = statuses.where((s) => s.isOutdated).toList();
    final needsTriage = statuses.where((s) => s.isNeedsTriage).toList();
    if (outdated.isEmpty && needsTriage.isEmpty) {
      print('✨ Everything is up to date! No updates required.');
      return;
    }
    if (outdated.isNotEmpty) {
      print(
        'ℹ️  Check mode active. ${outdated.length} item(s) available for update.',
      );
    }
    if (needsTriage.isNotEmpty) {
      print(
        '🔵 FYI: ${needsTriage.length} subsystem(s) have items needing human triage.',
      );
    }
    if (statuses.any(
      (s) => s.upkeeperId == 'brewfile' && (s.isOutdated || s.isNeedsTriage),
    )) {
      print(
        '💡 Tip: Run "upkeep triage" (or "upkeep check -i") to interactively manage Brewfile packages.',
      );
    }
  }
}
