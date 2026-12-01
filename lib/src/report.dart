const pubLockfileName = 'pubspec.lock';

abstract final class MatrixExit {
  static const passed = 0;
  static const regression = 1;
  static const incomplete = 2;
}

enum ResolutionMode {
  fresh,
  locked;

  List<String> get arguments => [
    '--suppress-analytics',
    'pub',
    'get',
    '--no-example',
    '--no-precompile',
    if (this == locked) '--enforce-lockfile',
  ];
}

enum Outcome {
  resolved,
  conflict,
  lockfileRejected,
  unsupported,
  toolFailure,
  timeout;

  bool get isRejection => this == conflict || this == lockfileRejected;
}

enum Verdict { passed, regression, improved, alreadyFailing, indeterminate }

final class SdkIdentity {
  const SdkIdentity(this.flutterVersion, this.dartVersion, this.revision);

  final String flutterVersion;
  final String dartVersion;
  final String revision;

  Map<String, Object> toJson() => {
    'flutterVersion': flutterVersion,
    'dartVersion': dartVersion,
    'revision': revision,
  };
}

final class Resolution {
  Resolution(
    this.outcome, {
    this.diagnostic,
    this.lockfileSha256,
    this.elapsedMilliseconds,
    Map<String, String> packages = const {},
  }) : packages = Map.unmodifiable(packages);

  final Outcome outcome;
  final String? diagnostic;
  final String? lockfileSha256;
  final int? elapsedMilliseconds;
  final Map<String, String> packages;

  Map<String, Object> toJson() => {
    'outcome': outcome.name,
    'diagnostic': ?diagnostic,
    'lockfileSha256': ?lockfileSha256,
    'elapsedMilliseconds': ?elapsedMilliseconds,
    if (outcome == Outcome.resolved) 'packages': packages,
  };
}

final class MatrixCell {
  const MatrixCell(this.sdkNumber, this.sdk, this.baseline, this.candidate);

  final int sdkNumber;
  final SdkIdentity? sdk;
  final Resolution baseline;
  final Resolution candidate;

  Verdict get verdict => switch ((baseline.outcome, candidate.outcome)) {
    (Outcome.resolved, Outcome.resolved) => Verdict.passed,
    (Outcome.resolved, final after) when after.isRejection =>
      Verdict.regression,
    (final before, Outcome.resolved) when before.isRejection =>
      Verdict.improved,
    (final before, final after) when before.isRejection && after.isRejection =>
      Verdict.alreadyFailing,
    _ => Verdict.indeterminate,
  };

  Map<String, Object> toJson() => {
    'sdkNumber': sdkNumber,
    if (sdk case final identity?) 'sdk': identity.toJson(),
    'baseline': baseline.toJson(),
    'candidate': candidate.toJson(),
    'verdict': verdict.name,
  };
}

final class MatrixReport {
  MatrixReport({
    required this.baseCommit,
    required this.candidateCommit,
    required this.mode,
    required this.startedAt,
    required Iterable<MatrixCell> cells,
  }) : cells = List.unmodifiable(cells);

  final String baseCommit;
  final String candidateCommit;
  final ResolutionMode mode;
  final DateTime startedAt;
  final List<MatrixCell> cells;

  int get exitCode {
    if (cells.any((cell) => cell.verdict == Verdict.regression)) {
      return MatrixExit.regression;
    }
    if (cells.any(
      (cell) =>
          cell.verdict == Verdict.indeterminate ||
          cell.verdict == Verdict.alreadyFailing,
    )) {
      return MatrixExit.incomplete;
    }
    return MatrixExit.passed;
  }

  Map<String, Object> toJson() => {
    'schemaVersion': 1,
    'phase': 'pubResolution',
    'baseCommit': baseCommit,
    'candidateCommit': candidateCommit,
    'mode': mode.name,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'flutterArguments': mode.arguments,
    'cells': cells.map((cell) => cell.toJson()).toList(),
    'exitCode': exitCode,
  };
}
