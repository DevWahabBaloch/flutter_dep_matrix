import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter_dep_matrix/src/compare.dart';
import 'package:flutter_dep_matrix/src/process_runner.dart';
import 'package:flutter_dep_matrix/src/render.dart';
import 'package:flutter_dep_matrix/src/report.dart';
import 'package:flutter_dep_matrix/src/snapshot.dart';

const _maxSdks = 8;
const _minTimeoutSeconds = 1;
const _signalExitOffset = 128;
const _defaultTimeoutSeconds = 120;
const _maxTimeoutSeconds = 900;

Future<void> main(List<String> arguments) async {
  final parser = _argumentParser();
  final usage =
      'Usage: flutter_dep_matrix compare --base REF --sdk /path/to/bin/flutter\n\n'
      '${parser.usage}';
  if (arguments.isEmpty ||
      (arguments.length == 1 && ['--help', '-h'].contains(arguments.single))) {
    stdout.writeln(usage);
    return;
  }

  try {
    if (!Platform.isMacOS && !Platform.isLinux) {
      throw const MatrixException(
        'This release supports macOS and Linux hosts.',
      );
    }
    if (arguments.first != 'compare') {
      throw const MatrixException('Expected the compare command. See --help.');
    }
    final options = parser.parse(arguments.skip(1));
    if (options.flag('help')) {
      stdout.writeln(usage);
      return;
    }
    exitCode = await _runComparison(options);
  } on ComparisonInterrupted catch (error) {
    stderr.writeln('Comparison interrupted by ${error.signal.name}.');
    exitCode = _signalExitOffset + error.signal.signalNumber;
  } on FormatException catch (error) {
    stderr.writeln('${error.message} See --help.');
    exitCode = MatrixExit.incomplete;
  } on MatrixException catch (error) {
    stderr.writeln(error.message);
    exitCode = MatrixExit.incomplete;
  } on ProcessException catch (error) {
    stderr.writeln('Could not run a required command: ${error.message}');
    exitCode = MatrixExit.incomplete;
  } on FileSystemException catch (error) {
    stderr.writeln('Filesystem operation failed: ${error.message}');
    exitCode = MatrixExit.incomplete;
  } on IOException catch (error) {
    stderr.writeln('Could not communicate with a required command: $error');
    exitCode = MatrixExit.incomplete;
  }
}

ArgParser _argumentParser() => ArgParser()
  ..addOption('repo', defaultsTo: '.', help: 'Git repository root.')
  ..addOption('base', help: 'Baseline Git ref.')
  ..addOption('candidate', defaultsTo: 'HEAD', help: 'Candidate Git ref.')
  ..addMultiOption(
    'sdk',
    splitCommas: false,
    help: 'Path to an installed Flutter executable. Repeat for each SDK.',
  )
  ..addOption(
    'mode',
    allowed: ResolutionMode.values.map((mode) => mode.name),
    defaultsTo: ResolutionMode.fresh.name,
    help: 'Resolve from scratch or verify each committed lockfile.',
  )
  ..addOption(
    'timeout',
    defaultsTo: '$_defaultTimeoutSeconds',
    help:
        'Seconds allowed per Flutter command ($_minTimeoutSeconds–$_maxTimeoutSeconds).',
  )
  ..addOption('json', help: 'Write versioned JSON to this path.')
  ..addOption('markdown', help: 'Write a CI summary to this path.')
  ..addFlag('quiet', negatable: false, help: 'Hide progress on stderr.')
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

Future<int> _runComparison(ArgResults options) async {
  final base = options.option('base');
  final candidate = options.option('candidate')!;
  final executables = options.multiOption('sdk');
  final timeout = int.tryParse(options.option('timeout')!);
  if (options.rest.isNotEmpty ||
      base == null ||
      base.trim().isEmpty ||
      candidate.trim().isEmpty ||
      executables.isEmpty ||
      executables.length > _maxSdks ||
      executables.any((value) => value.trim().isEmpty)) {
    throw const MatrixException(
      'Provide --base and between 1 and $_maxSdks --sdk paths. See --help.',
    );
  }
  if (timeout == null ||
      timeout < _minTimeoutSeconds ||
      timeout > _maxTimeoutSeconds) {
    throw const MatrixException(
      '--timeout must be between $_minTimeoutSeconds and $_maxTimeoutSeconds seconds.',
    );
  }

  final json = await _readReportPath(options.option('json'));
  final markdown = await _readReportPath(options.option('markdown'));
  await _checkDistinctReports(json, markdown);

  final cancellation = Cancellation();
  final signals = [
    ProcessSignal.sigint.watch().listen(cancellation.interrupt),
    ProcessSignal.sigterm.watch().listen(cancellation.interrupt),
  ];
  try {
    final report = await compare(
      root: options.option('repo')!,
      baseRef: base,
      candidateRef: candidate,
      executables: executables,
      mode: ResolutionMode.values.byName(options.option('mode')!),
      timeout: Duration(seconds: timeout),
      progress: options.flag('quiet') ? (_) {} : stderr.writeln,
      cancellation: cancellation,
    );
    if (json != null) await writeReport(json, renderJson(report));
    // A new file can reveal an alias on a case-insensitive volume.
    await _checkDistinctReports(json, markdown);
    cancellation.check();
    if (markdown != null) await writeReport(markdown, renderMarkdown(report));
    cancellation.check();
    stdout.write(renderText(report));
    return report.exitCode;
  } finally {
    await Future.wait(signals.map((signal) => signal.cancel()));
  }
}

Future<String?> _readReportPath(String? value) async {
  if (value == null) return null;
  if (value.trim().isEmpty) {
    throw const MatrixException('Report paths must be non-empty.');
  }
  return reportPath(value);
}

Future<void> _checkDistinctReports(String? json, String? markdown) async {
  if (json != null &&
      markdown != null &&
      await sameReportFile(json, markdown)) {
    throw const MatrixException('Use different paths for JSON and Markdown.');
  }
}
