// Static checks for the app and the Windows installer: formatting, analyzer
// lints, dart_code_linter metrics and unused code. Deprecation notices are
// listed but do not fail the run; every other diagnostic does.
//
//   dart scripts/check.dart
//
// It runs before the packages are fetched, so it imports none.
import 'dart:convert';
import 'dart:io';

/// What a check found: whether it passed, and what to show either way.
typedef _Outcome = ({bool passed, List<String> lines});

typedef _Check = ({String name, Future<_Outcome> Function() run});

final String _root = File.fromUri(Platform.script).parent.parent
    .resolveSymbolicLinksSync();

Future<void> main() async {
  final watch = Stopwatch()..start();
  final packages = [
    _Package('app', _root, ['lib', 'scripts']),
    _Package('installer', '$_root${Platform.pathSeparator}installer', ['lib']),
  ];

  // One at a time, as a second Flutter command waits for the first anyway.
  for (final package in packages) {
    final fetched = await package.fetch();
    if (!fetched.passed) {
      _report('${package.name} pub get', fetched, watch.elapsed);
      exit(1);
    }
  }

  // The slowest first, so none of them is left to run alone at the end.
  final checks = [
    for (final package in packages)
      (name: '${package.name} analyze', run: package.analyze),
    for (final package in packages) ...[
      package.linter('unused code', ['check-unused-code', '--fatal-unused']),
      package.linter('metrics', [
        'analyze',
        '--set-exit-on-violation-level=warning',
        '--fatal-style',
        '--fatal-performance',
        '--fatal-warnings',
      ]),
      package.linter('unused files', ['check-unused-files', '--fatal-unused']),
    ],
    for (final package in packages)
      (name: '${package.name} format', run: package.format),
  ];
  final failed = <String>[];
  final waiting = checks.iterator;
  Future<void> work() async {
    while (waiting.moveNext()) {
      final check = waiting.current;
      final taken = Stopwatch()..start();
      final outcome = await check.run();
      _report(check.name, outcome, taken.elapsed);
      if (!outcome.passed) failed.add(check.name);
    }
  }

  await Future.wait([
    for (var i = 0; i < Platform.numberOfProcessors; i++) work(),
  ]);

  final total = _seconds(watch.elapsed);
  if (failed.isNotEmpty) {
    stdout.writeln('\nFailed in $total: ${failed.join(', ')}');
    exit(1);
  }
  stdout.writeln('\nAll ${checks.length} checks passed in $total.');
}

class _Package {
  _Package(this.name, this.folder, this.sources);
  final String name;
  final String folder;

  /// The folders whose formatting is checked.
  final List<String> sources;

  Future<_Outcome> fetch() async {
    final result = await Process.run(
      'flutter',
      ['pub', 'get', '--enforce-lockfile'],
      workingDirectory: folder,
      // flutter is a batch file there.
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return _exit(result);
  }

  Future<_Outcome> format() async {
    final result = await _dart([
      'format',
      '--output=none',
      '--set-exit-if-changed',
      ...sources,
    ]);
    return _exit(result);
  }

  _Check linter(String label, List<String> arguments) => (
    name: '$name $label',
    run: () async {
      final [command, ...flags] = arguments;
      final result = await _dart([
        'run',
        'dart_code_linter:metrics',
        command,
        'lib',
        ...flags,
      ]);
      return _exit(result);
    },
  );

  Future<_Outcome> analyze() async {
    final result = await _dart(['analyze', '--format=machine', '.']);
    final deprecations = <String, int>{};
    final problems = <String>[];
    for (final line in LineSplitter.split('${result.stdout}')) {
      if (!line.startsWith(RegExp(r'(INFO|WARNING|ERROR)\|'))) continue;
      // Both separators and backslashes within a field are escaped.
      final [severity, _, code, path, row, column, _, message] = [
        for (final field in line.split(RegExp(r'(?<!\\)\|')))
          field.replaceAllMapped(RegExp(r'\\(.)'), (match) => match[1]!),
      ];
      if (code == 'DEPRECATED_MEMBER_USE') {
        deprecations[message] = (deprecations[message] ?? 0) + 1;
        continue;
      }
      final file = path.startsWith(_root)
          ? path.substring(_root.length + 1)
          : path;
      problems.add(
        '${severity.toLowerCase()} $file:$row:$column $message '
        '[${code.toLowerCase()}]',
      );
    }
    // Failing without a finding, the analyzer itself went wrong. The exit
    // code does not tell the rest: it is 0 when all findings are hints.
    if (deprecations.isEmpty && problems.isEmpty && result.exitCode != 0) {
      return (passed: false, lines: _plain(result));
    }
    return (
      passed: problems.isEmpty,
      lines: [
        for (final MapEntry(key: message, value: count) in deprecations.entries)
          'deprecated x$count: $message',
        ...problems,
      ],
    );
  }

  Future<ProcessResult> _dart(List<String> arguments) => Process.run(
    Platform.resolvedExecutable,
    arguments,
    workingDirectory: folder,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

/// The outcome of a command that tells by its exit code; its output matters
/// only when it failed.
_Outcome _exit(ProcessResult result) => result.exitCode == 0
    ? (passed: true, lines: const <String>[])
    : (passed: false, lines: _plain(result));

void _report(String name, _Outcome outcome, Duration taken) {
  final mark = outcome.passed ? 'ok  ' : 'FAIL';
  stdout.writeln('$mark  $name  ${_seconds(taken)}');
  for (final line in outcome.lines) {
    stdout.writeln('      $line');
  }
}

String _seconds(Duration time) =>
    '${(time.inMilliseconds / 1000).toStringAsFixed(1)}s';

/// The output of [result] without the colors and the progress spinner the
/// linter draws even when nobody watches.
List<String> _plain(ProcessResult result) => [
  for (final line
      in '${result.stdout}\n${result.stderr}'
          .replaceAll(RegExp(r'\x1B\[[0-9;]*[A-Za-z]'), '')
          .split(RegExp(r'[\r\n]+')))
    if (line.trim().isNotEmpty &&
        !line.trimLeft().startsWith(RegExp('[\u2800-\u28FF✔]')))
      line.trimRight(),
];
