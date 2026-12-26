import 'dart:io';

import 'package:checks/checks.dart';
import 'package:test/test.dart';
import 'package:upkeep/upkeep.dart';

void main() {
  group('GuacamoleUpkeeper', () {
    test('detects outdated containers when pending in auto-update', () async {
      final upkeeper = GuacamoleUpkeeper(
        processRunner: (executable, args) async {
          if (args.contains('auto-update')) {
            return ProcessResult(0, 0, '''
[
  {
    "Unit": "guac-pod.service",
    "Container": "922eb7b54c3f",
    "ContainerName": "guacamole",
    "Image": "docker.io/guacamole/guacamole:latest",
    "Policy": "registry",
    "Updated": "pending"
  }
]
''', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.outdated);
      check(status.summary).contains('Updates available for: guacamole');
    });

    test('detects up to date when none pending', () async {
      final upkeeper = GuacamoleUpkeeper(
        processRunner: (executable, args) async {
          if (args.contains('auto-update')) {
            return ProcessResult(0, 0, '''
[
  {
    "Unit": "guac-pod.service",
    "Container": "b55eb6936f75",
    "ContainerName": "guacd",
    "Image": "docker.io/guacamole/guacd:latest",
    "Policy": "registry",
    "Updated": "false"
  }
]
''', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).contains('Guacamole stack is up to date');
    });

    test('treats JSON null output as up to date without throwing', () async {
      final upkeeper = GuacamoleUpkeeper(
        processRunner: (executable, args) async =>
            ProcessResult(0, 0, 'null\n', ''),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.summary).contains('Guacamole stack is up to date');
      check(status.details).isEmpty;
    });

    test(
      'surfaces failed and unexpected container statuses as error',
      () async {
        final upkeeper = GuacamoleUpkeeper(
          processRunner: (executable, args) async => ProcessResult(0, 0, '''
[
  {
    "Unit": "guac-pod.service",
    "ContainerName": "guacamole",
    "Image": "docker.io/guacamole/guacamole:latest",
    "Updated": "failed"
  },
  {
    "Unit": "guac-pod.service",
    "ContainerName": "guacd",
    "Image": "docker.io/guacamole/guacd:latest",
    "Updated": "unknown-state"
  }
]
''', ''),
        );

        final status = await upkeeper.check();
        check(status.state).equals(UpkeepState.error);
        check(status.summary).contains('guacamole');
        check(status.summary).contains('guacd');
        check(status.details).deepEquals([
          'Container "guacamole" (docker.io/guacamole/guacamole:latest) update check failed',
          'Container "guacd" (docker.io/guacamole/guacd:latest) has unexpected status: unknown-state',
        ]);
        check(status.errorMessage).isNotNull();
      },
    );

    test('ignores non-Guacamole containers in auto-update output', () async {
      final upkeeper = GuacamoleUpkeeper(
        processRunner: (executable, args) async => ProcessResult(0, 0, '''
[
  {
    "Unit": "motioneye.service",
    "ContainerName": "motioneye",
    "Image": "ghcr.io/motioneye-project/motioneye:edge",
    "Updated": "pending"
  },
  {
    "Unit": "guac-oauth2-proxy.service",
    "ContainerName": "oauth2-proxy",
    "Image": "quay.io/oauth2-proxy/oauth2-proxy:latest",
    "Updated": "up-to-date"
  }
]
''', ''),
      );

      final status = await upkeeper.check();
      check(status.state).equals(UpkeepState.upToDate);
      check(status.details).deepEquals([
        'Container "oauth2-proxy" (quay.io/oauth2-proxy/oauth2-proxy:latest) is up to date',
      ]);
    });

    test('update succeeds with verbose output', () async {
      final upkeeper = GuacamoleUpkeeper(
        processRunner: (executable, args) async => ProcessResult(
          0,
          0,
          'UNIT  CONTAINER  IMAGE  POLICY  UPDATED\n',
          '',
        ),
      );

      final result = await upkeeper.update(verbose: true);
      check(result.success).isTrue;
      check(result.message).contains('updated successfully');
    });
  });
}
