import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'report.dart';

String renderJson(MatrixReport report) =>
    '${const JsonEncoder.withIndent('  ').convert(report.toJson())}\n';

String renderText(MatrixReport report) {
  final output = StringBuffer()
    ..writeln('Flutter dependency comparison · ${report.mode.name}')
    ..writeln('Baseline   ${report.baseCommit}')
    ..writeln('Candidate  ${report.candidateCommit}')
    ..writeln();
  for (final cell in report.cells) {
    output
      ..writeln('${_sdkLabel(cell)} · ${_verdict(cell.verdict)}')
      ..writeln(
        '  ${cell.baseline.outcome.name} → ${cell.candidate.outcome.name}',
      );
    for (final (side, evidence) in _diagnostics(cell)) {
      output.writeln('  $side: ${evidence.replaceAll('\n', '\n    | ')}');
    }
    for (final change in _changedPackages(cell).take(8)) {
      output.writeln('  $change');
    }
    output.writeln();
  }
  return (output
        ..writeln('Reproduce in a disposable checkout at the reported commit.')
        ..writeln(_reproduction(report.mode)))
      .toString();
}

String renderMarkdown(MatrixReport report) {
  final output = StringBuffer()
    ..writeln('## Flutter dependency comparison')
    ..writeln()
    ..writeln('- Mode: ${report.mode.name}')
    ..writeln('- Baseline: `${report.baseCommit}`')
    ..writeln('- Candidate: `${report.candidateCommit}`')
    ..writeln()
    ..writeln('| SDK | Baseline | Candidate | Result |')
    ..writeln('| --- | --- | --- | --- |');
  for (final cell in report.cells) {
    output.writeln(
      '| ${_sdkLabel(cell)} | ${cell.baseline.outcome.name} | '
      '${cell.candidate.outcome.name} | ${_verdict(cell.verdict)} |',
    );
  }
  for (final cell in report.cells) {
    final diagnostics = _diagnostics(cell).toList();
    final changes = _changedPackages(cell).toList();
    if (diagnostics.isEmpty && changes.isEmpty) continue;
    output
      ..writeln()
      ..writeln('### ${_sdkLabel(cell)}');
    if (diagnostics.isNotEmpty) {
      for (final (side, evidence) in diagnostics) {
        output
          ..writeln()
          ..writeln(side)
          ..writeln()
          ..writeln(_indented(evidence));
      }
    }
    if (changes.isNotEmpty) {
      output
        ..writeln()
        ..writeln('Resolved package changes')
        ..writeln()
        ..writeln(_indented(changes.take(20).join('\n')));
      if (changes.length > 20) {
        output.writeln('\n${changes.length - 20} more in the JSON report.');
      }
    }
  }
  return (output
        ..writeln()
        ..writeln('Reproduce in a disposable checkout at the reported commit.')
        ..writeln()
        ..writeln(_indented(_reproduction(report.mode))))
      .toString();
}

/// Resolve existing parent aliases without creating directories on validation.
Future<String> reportPath(String destination) async {
  final absolute = p.normalize(p.absolute(destination));
  var parent = Directory(p.dirname(absolute));
  final suffix = [p.basename(absolute)];
  while (!await parent.exists()) {
    final next = parent.parent;
    if (next.path == parent.path) {
      throw FileSystemException(
        'Could not resolve report directory.',
        absolute,
      );
    }
    suffix.add(p.basename(parent.path));
    parent = next;
  }
  return p.joinAll([await parent.resolveSymbolicLinks(), ...suffix.reversed]);
}

Future<bool> sameReportFile(String first, String second) async =>
    first == second ||
    (await File(first).exists() &&
        await File(second).exists() &&
        await FileSystemEntity.identical(first, second));

Future<void> writeReport(String destination, String content) async {
  final file = File(p.absolute(destination));
  await file.parent.create(recursive: true);
  final temporary = await file.parent.createTemp('.flutter_dep_matrix_');
  try {
    final pending = await File(
      p.join(temporary.path, 'report'),
    ).writeAsString(content, flush: true);
    await pending.rename(file.path);
  } finally {
    await temporary.delete(recursive: true);
  }
}

String _sdkLabel(MatrixCell cell) => switch (cell.sdk) {
  final sdk? =>
    'SDK ${cell.sdkNumber}: Flutter ${sdk.flutterVersion} / Dart ${sdk.dartVersion}',
  null => 'SDK ${cell.sdkNumber}',
};

String _verdict(Verdict verdict) => switch (verdict) {
  Verdict.passed => 'passed',
  Verdict.regression => 'regression',
  Verdict.improved => 'improved',
  Verdict.alreadyFailing => 'already failing',
  Verdict.indeterminate => 'indeterminate',
};

Iterable<(String, String)> _diagnostics(MatrixCell cell) sync* {
  if (cell.baseline.diagnostic case final value?) yield ('Baseline', value);
  if (cell.candidate.diagnostic case final value?
      when value != cell.baseline.diagnostic) {
    yield ('Candidate', value);
  }
}

Iterable<String> _changedPackages(MatrixCell cell) sync* {
  if (cell.verdict != Verdict.passed) return;
  final before = cell.baseline.packages;
  final after = cell.candidate.packages;
  final packages = {...before.keys, ...after.keys}.toList()..sort();
  for (final package in packages) {
    if (before[package] != after[package]) {
      yield '$package ${before[package] ?? '—'} → ${after[package] ?? '—'}';
    }
  }
}

String _indented(String text) =>
    text.split('\n').map((line) => '    $line').join('\n');

String _reproduction(ResolutionMode mode) => [
  if (mode == ResolutionMode.fresh) 'rm -f $pubLockfileName',
  'flutter ${mode.arguments.join(' ')}',
].join('\n');
