import 'dart:io';

import 'package:path/path.dart' as p;

/// Optional sink override for [warnDiagnostic] (primarily for unit tests).
void Function(String line)? diagnosticSinkOverride;

/// Emits a concise diagnostic warning to `stderr` (never `stdout`, so `--json`
/// output stays valid) when a non-fatal error is caught and execution continues.
void warnDiagnostic(String scope, String message, [Object? error]) {
  final line = error != null
      ? '[$scope] $message: $error'
      : '[$scope] $message';
  final sink = diagnosticSinkOverride;
  if (sink != null) {
    sink(line);
  } else {
    stderr.writeln(line);
  }
}

/// Returns whether this host is a gLinux Cloudtop workstation.
bool isCloudtopHost({bool? override}) {
  if (override != null) return override;
  return Platform.isLinux &&
      (Directory('/google/src').existsSync() ||
          File('/etc/glinux-release').existsSync());
}

/// Resolves the user's home directory, warning to `stderr` if `$HOME` is unset.
String resolveHomeDir({String Function()? override}) {
  if (override != null) return override();
  final home = Platform.environment['HOME'];
  if (home != null && home.isNotEmpty) return home;
  final fallback = Directory.current.path;
  warnDiagnostic(
    'upkeep',
    'HOME environment variable is unset; falling back to $fallback',
  );
  return fallback;
}

/// Builds a copy of [baseEnv] (defaulting to [Platform.environment]) with
/// standard tool directories appended to `PATH` when missing so non-login
/// shells (cron, IDEs, agent subprocesses) can locate `brew`, `mise`, `gh`,
/// `dart`, `flutter`, `go`, etc.
Map<String, String> extendedPathEnvironment({
  Map<String, String>? baseEnv,
  String? homeDir,
}) {
  final env = Map<String, String>.of(baseEnv ?? Platform.environment);
  final home = homeDir ?? env['HOME'];
  final separator = Platform.isWindows ? ';' : ':';
  final currentPath = env['PATH'] ?? '';
  final existing = currentPath
      .split(separator)
      .where((entry) => entry.isNotEmpty)
      .toSet();

  final extraDirs = <String>[
    if (home != null && home.isNotEmpty) ...[
      p.join(home, '.local', 'state', 'Dart', 'install', 'bin'),
      p.join(home, '.local', 'bin'),
      p.join(home, '.local', 'share', 'mise', 'shims'),
      p.join(home, 'github', 'flutter', 'bin'),
      p.join(home, 'go', 'bin'),
      p.join(home, '.cargo', 'bin'),
    ],
    if (!Platform.isWindows) ...[
      '/opt/homebrew/bin',
      '/opt/homebrew/sbin',
      '/home/linuxbrew/.linuxbrew/bin',
      '/home/linuxbrew/.linuxbrew/sbin',
      '/usr/local/bin',
    ],
  ];

  final merged = <String>[
    ...currentPath.split(separator).where((entry) => entry.isNotEmpty),
    for (final dir in extraDirs)
      if (existing.add(dir)) dir,
  ];

  env['PATH'] = merged.join(separator);
  return env;
}

/// Default `ProcessRunner` that extends `PATH` with standard tool directories.
Future<ProcessResult> defaultProcessRunner(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments, environment: extendedPathEnvironment());
