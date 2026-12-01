import 'package:flutter_dep_matrix/src/process_runner.dart';
import 'package:flutter_dep_matrix/src/pub_diagnostics.dart';
import 'package:flutter_dep_matrix/src/report.dart';
import 'package:test/test.dart';

CommandResult _failure(
  String evidence, {
  bool timeout = false,
  bool truncated = false,
}) => CommandResult(
  exitCode: 1,
  stdout: '',
  stderr: evidence,
  timedOut: timeout,
  truncated: truncated,
  elapsedMilliseconds: 10,
);

void main() {
  test('preserves a solver conflict and redacts credential URLs and paths', () {
    final result = classifyPubFailure(
      _failure(
        '\x1b[32mBecause app at /Users/private/work depends on alpha from '
        'https://username:secret@example.invalid/path?token=secret, '
        'version solving failed.\x1b[0m',
      ),
      ResolutionMode.fresh,
      ['/Users/private'],
    );
    expect(result.outcome, Outcome.conflict);
    expect(result.diagnostic, contains('<local path>/work'));
    expect(result.diagnostic, contains('<URL redacted>'));
    expect(result.diagnostic, isNot(contains('secret')));
    expect(result.diagnostic, isNot(contains('\x1b')));
  });

  test('redacts credentials in URLs containing a private path', () {
    final result = classifyPubFailure(
      _failure(
        'Because app depends on alpha from '
        'https://example.invalid/Users/private?token=secret, '
        'version solving failed.',
      ),
      ResolutionMode.fresh,
      ['/Users/private'],
    );
    expect(result.outcome, Outcome.conflict);
    expect(result.diagnostic, contains('<URL redacted>'));
    expect(result.diagnostic, isNot(contains('token')));
    expect(result.diagnostic, isNot(contains('secret')));
  });

  test('keeps an infrastructure failure distinct from a solver conflict', () {
    final result = classifyPubFailure(
      _failure('Failed host lookup.\n\nBecause x, version solving failed.'),
      ResolutionMode.fresh,
      [],
    );
    expect(result.outcome, Outcome.toolFailure);
  });

  test('recognizes an enforced-lockfile failure only in locked mode', () {
    final result = _failure(
      'Unable to satisfy `pubspec.yaml` using `pubspec.lock`.',
    );
    expect(
      classifyPubFailure(result, ResolutionMode.locked, []).outcome,
      Outcome.lockfileRejected,
    );
    expect(
      classifyPubFailure(result, ResolutionMode.fresh, []).outcome,
      Outcome.toolFailure,
    );
  });

  test('a network error takes precedence over a lockfile summary', () {
    final result = classifyPubFailure(
      _failure(
        'Failed host lookup.\nUnable to satisfy pubspec.yaml using pubspec.lock.',
      ),
      ResolutionMode.locked,
      [],
    );
    expect(result.outcome, Outcome.toolFailure);
  });

  test('prefers timeout and capture errors to partial solver diagnostics', () {
    const diagnostic = 'Because x, version solving failed.';
    expect(
      classifyPubFailure(
        _failure(diagnostic, timeout: true),
        ResolutionMode.fresh,
        [],
      ).outcome,
      Outcome.timeout,
    );
    expect(
      classifyPubFailure(
        _failure(diagnostic, truncated: true),
        ResolutionMode.fresh,
        [],
      ).outcome,
      Outcome.toolFailure,
    );
  });

  test('bounds known diagnostics while retaining the conflict marker', () {
    final result = classifyPubFailure(
      _failure('Because ${'x' * 3000}, version solving failed.'),
      ResolutionMode.fresh,
      [],
    );
    expect(result.outcome, Outcome.conflict);
    expect(result.diagnostic, endsWith('version solving failed.'));
    expect(result.diagnostic!.length, lessThan(2020));
  });
}
