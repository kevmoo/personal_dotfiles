import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('MiseUpkeeper', () {
    test(
      'check returns upToDate when outdated, prunable, and audit are clean',
      () async {
        final upkeeper = MiseUpkeeper(
          processRunner: (exe, args) async => switch (args) {
            ['outdated', '--json'] => ProcessResult(0, 0, '{}', ''),
            ['ls', '--prunable', '--json'] => ProcessResult(0, 0, '{}', ''),
            ['audit', '--json'] => ProcessResult(
              0,
              0,
              jsonEncode({
                'vulnerabilities': const <Object>[],
                'unchecked': const <Object>[],
              }),
              '',
            ),
            _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
          },
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
        check(status.summary).equals('All tool versions current');
      },
    );

    test('check reports outdated when only prunable versions exist', () async {
      final upkeeper = MiseUpkeeper(
        processRunner: (exe, args) async => switch (args) {
          ['outdated', '--json'] => ProcessResult(0, 0, '{}', ''),
          ['ls', '--prunable', '--json'] => ProcessResult(
            0,
            0,
            jsonEncode({
              'node': [
                {'version': '22.22.0', 'installed': true, 'active': false},
              ],
              'duckdb': [
                {'version': '1.5.6', 'installed': true, 'active': false},
              ],
            }),
            '',
          ),
          ['audit', '--json'] => ProcessResult(
            0,
            0,
            '{"vulnerabilities":[]}',
            '',
          ),
          _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).equals('2 prunable');
      check(status.details)
          .deepEquals(['Prunable: node@22.22.0', 'Prunable: duckdb@1.5.6']);
      check(status.actionHint).isNull;
    });

    test('check reports needsTriage with grouped advisories when mise audit exits 1', () async {
      final auditJson = jsonEncode({
        'vulnerabilities': [
          {
            'tool': 'go',
            'version': '1.25.14',
            'id': 'GO-2026-6599',
            'fixed': ['1.26.9', '1.27.2'],
          },
          {
            'tool': 'go',
            'version': '1.25.14',
            'id': 'GO-2026-6600',
            'fixed': ['1.27.2'],
          },
        ],
        'unchecked': const <Object>[],
      });

      final upkeeper = MiseUpkeeper(
        processRunner: (exe, args) async => switch (args) {
          ['outdated', '--json'] => ProcessResult(0, 0, '{}', ''),
          ['ls', '--prunable', '--json'] => ProcessResult(0, 0, '{}', ''),
          ['audit', '--json'] => ProcessResult(0, 1, auditJson, ''),
          _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.needsTriage);
      check(status.summary).equals('1 vulnerable');
      check(status.details).deepEquals([
        'Vulnerable: go@1.25.14 (2 advisories; fixed in 1.26.9, 1.27.2)',
      ]);
      check(status.actionHint).isNotNull().contains('config.toml');
    });

    test(
      'check ignores unfixable mise audit advisories with empty fixed list',
      () async {
        final auditJson = jsonEncode({
          'vulnerabilities': [
            {
              'tool': 'firebase',
              'version': '16.0.1',
              'id': 'GO-2024-2808',
              'fixed': const <String>[],
            },
          ],
          'unchecked': const <Object>[],
        });

        final upkeeper = MiseUpkeeper(
          processRunner: (exe, args) async => switch (args) {
            ['outdated', '--json'] => ProcessResult(0, 0, '{}', ''),
            ['ls', '--prunable', '--json'] => ProcessResult(0, 0, '{}', ''),
            ['audit', '--json'] => ProcessResult(0, 1, auditJson, ''),
            _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
          },
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
      },
    );

    test(
      'check combines outdated, prunable, and vulnerable findings as outdated',
      () async {
        final upkeeper = MiseUpkeeper(
          processRunner: (exe, args) async => switch (args) {
            ['outdated', '--json'] => ProcessResult(
              0,
              0,
              jsonEncode({
                'bun': {'current': '1.4.0', 'latest': '1.5.0'},
              }),
              '',
            ),
            ['ls', '--prunable', '--json'] => ProcessResult(
              0,
              0,
              jsonEncode({
                'node': [
                  {'version': '22.22.0'},
                ],
              }),
              '',
            ),
            ['audit', '--json'] => ProcessResult(
              0,
              1,
              jsonEncode({
                'vulnerabilities': [
                  {
                    'tool': 'go',
                    'version': '1.25.14',
                    'id': 'GO-2026-1',
                    'fixed': ['1.27.2'],
                  },
                ],
              }),
              '',
            ),
            _ => ProcessResult(0, 1, '', 'unexpected $exe $args'),
          },
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.outdated);
        check(status.summary)
            .equals('1 tool version(s) outdated, 1 prunable, 1 vulnerable');
        check(status.actionHint).isNotNull().contains('mise audit');
        check(status.details).deepEquals([
          'bun (1.4.0 -> 1.5.0)',
          'Prunable: node@22.22.0',
          'Vulnerable: go@1.25.14 (1 advisory; fixed in 1.27.2)',
        ]);
      },
    );

    test(
      'check tolerates unsupported prunable and audit subcommands',
      () async {
        final upkeeper = MiseUpkeeper(
          processRunner: (exe, args) async => switch (args) {
            ['outdated', '--json'] => ProcessResult(0, 0, '{}', ''),
            ['ls', '--prunable', '--json'] => ProcessResult(
              0,
              2,
              '',
              'unknown flag',
            ),
            ['audit', '--json'] => ProcessResult(
              0,
              2,
              '',
              'unknown subcommand',
            ),
            _ => ProcessResult(0, 1, '', 'unexpected'),
          },
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.upToDate);
      },
    );

    test('update runs upgrade, prune -y, and cache prune in order', () async {
      final calls = <List<String>>[];
      final upkeeper = MiseUpkeeper(
        processRunner: (exe, args) async {
          calls.add([exe, ...args]);
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await upkeeper.update();
      check(result.success).isTrue;
      check(calls).deepEquals([
        ['mise', 'upgrade'],
        ['mise', 'prune', '-y'],
        ['mise', 'cache', 'prune'],
      ]);
    });

    test('update surfaces mise prune failure stderr cleanly', () async {
      final upkeeper = MiseUpkeeper(
        processRunner: (exe, args) async => switch (args) {
          ['upgrade'] => ProcessResult(0, 0, '', ''),
          ['prune', '-y'] => ProcessResult(
            0,
            1,
            '',
            'rm: .npmrc: Operation not permitted',
          ),
          _ => ProcessResult(0, 0, '', ''),
        },
      );

      final result = await upkeeper.update();
      check(result.success).isFalse;
      check(result.message).contains('mise prune -y exited with code 1');
      check(result.errorMessage)
          .isNotNull()
          .contains('Operation not permitted');
    });
  });
}
