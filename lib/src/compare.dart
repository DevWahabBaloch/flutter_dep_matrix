import 'dart:io';

import 'package:path/path.dart' as p;

import 'process_runner.dart';
import 'pub_resolution.dart';
import 'report.dart';
import 'snapshot.dart';

Future<MatrixReport> compare({
  required String root,
  required String baseRef,
  required String candidateRef,
  required List<String> executables,
  required ResolutionMode mode,
  required Duration timeout,
  required void Function(String message) progress,
  Cancellation? cancellation,
}) async {
  cancellation?.check();
  final startedAt = DateTime.now().toUtc();
  final repository = await GitRepository.open(root);
  final base = await repository.commit(baseRef);
  final candidate = await repository.commit(candidateRef);
  final paths = <String>{};
  final cells = <MatrixCell>[];
  for (final (index, executable) in executables.indexed) {
    cancellation?.check();
    final number = index + 1;
    progress('SDK $number of ${executables.length}');
    final path = await _canonicalFile(executable);
    if (path case final file? when !paths.add(file)) {
      throw const MatrixException(
        'Each --sdk must select a distinct executable.',
      );
    }
    SdkIdentity? sdk;
    if (path != null) {
      try {
        sdk = await readSdkIdentity(
          path,
          Directory.systemTemp.path,
          timeout,
          cancellation: cancellation,
        );
      } on IOException {
        sdk = null;
      }
    }
    if (sdk == null || path == null) {
      final failure = Resolution(
        Outcome.toolFailure,
        diagnostic:
            'Could not identify this SDK. Set --sdk to an installed Flutter executable.',
      );
      cells.add(MatrixCell(number, null, failure, failure));
      continue;
    }
    progress(
      'Flutter ${sdk.flutterVersion} · baseline ${base.substring(0, 12)}',
    );
    cancellation?.check();
    final before = await repository.withSnapshot(
      base,
      (root) =>
          resolvePub(path, root, mode, timeout, cancellation: cancellation),
    );
    progress(
      'Flutter ${sdk.flutterVersion} · candidate ${candidate.substring(0, 12)}',
    );
    cancellation?.check();
    final after = await repository.withSnapshot(
      candidate,
      (root) =>
          resolvePub(path, root, mode, timeout, cancellation: cancellation),
    );
    cells.add(MatrixCell(number, sdk, before, after));
  }
  cancellation?.check();
  return MatrixReport(
    baseCommit: base,
    candidateCommit: candidate,
    mode: mode,
    startedAt: startedAt,
    cells: cells,
  );
}

Future<String?> _canonicalFile(String value) async {
  final file = File(p.absolute(value));
  try {
    if (!await file.exists()) return null;
    return await file.resolveSymbolicLinks();
  } on FileSystemException {
    return null;
  }
}
