import 'dart:convert';
import 'dart:io';

import 'package:flutter_dep_matrix/src/compare.dart';
import 'package:flutter_dep_matrix/src/report.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _manifest = '''
name: matrix_fixture
environment:
  sdk: '>=3.8.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
''';

void main() {
  late Directory fixture;
  late Directory repo;
  late File pubspec;
  late String baseline;

  setUp(() async {
    fixture = await Directory.systemTemp.createTemp('matrix_test_');
    repo = await Directory(p.join(fixture.path, 'repo')).create();
    await _git(repo, ['init', '--quiet']);
    pubspec = File(p.join(repo.path, 'pubspec.yaml'));
    await pubspec.writeAsString(_manifest);
    baseline = await _commit(repo, 'baseline');
  });

  tearDown(() => fixture.delete(recursive: true));

  Future<MatrixReport> check(
    List<String> sdks, {
    ResolutionMode mode = ResolutionMode.fresh,
    String? base,
    Duration timeout = const Duration(seconds: 15),
  }) => compare(
    root: repo.path,
    baseRef: base ?? baseline,
    candidateRef: 'HEAD',
    executables: sdks,
    mode: mode,
    timeout: timeout,
    progress: (_) {},
  );

  test('isolates dirty files and reports different outcomes per SDK', () async {
    final first = await _sdk(fixture, '3.41.9', rejectsCandidate: true);
    final second = await _sdk(fixture, '3.44.0');
    await pubspec.writeAsString('$_manifest  collection: any\n');
    final candidate = await _commit(repo, 'candidate');
    const dirty = 'dirty uncommitted manifest';
    await pubspec.writeAsString(dirty);

    final report = await check([first, second]);
    expect(report.exitCode, 1);
    expect(report.baseCommit, baseline);
    expect(report.candidateCommit, candidate);
    expect(report.cells.map((cell) => cell.verdict), [
      Verdict.regression,
      Verdict.passed,
    ]);
    expect(report.cells.last.baseline.packages, {'flutter': '0.0.0'});
    expect(report.toJson()['schemaVersion'], 1);
    expect(await pubspec.readAsString(), dirty);
    expect(await File(p.join(repo.path, 'pubspec.lock')).exists(), isFalse);
    expect(
      (await _git(repo, [
        'worktree',
        'list',
        '--porcelain',
      ])).split('\n').where((line) => line.startsWith('worktree ')),
      hasLength(1),
    );
  });

  test('a missing SDK leaves its result indeterminate', () async {
    final sdk = await _sdk(fixture, '3.41.9');
    final report = await check([p.join(fixture.path, 'absent'), sdk]);
    expect(report.exitCode, 2);
    expect(report.cells.map((cell) => cell.verdict), [
      Verdict.indeterminate,
      Verdict.passed,
    ]);
  });

  test(
    'a timeout is indeterminate and the temporary worktrees are removed',
    () async {
      final sdk = await _sdk(fixture, '3.41.9', stall: true);
      final report = await check([sdk], timeout: const Duration(seconds: 1));
      expect(report.exitCode, 2);
      expect(
        report.cells.single.baseline.outcome,
        Outcome.timeout,
        reason: report.cells.single.baseline.diagnostic,
      );
      expect(
        report.cells.single.candidate.outcome,
        Outcome.timeout,
        reason: report.cells.single.candidate.diagnostic,
      );
      expect(
        (await _git(repo, [
          'worktree',
          'list',
          '--porcelain',
        ])).split('\n').where((line) => line.startsWith('worktree ')),
        hasLength(1),
      );
    },
  );

  test('rejects unsupported entries and missing committed lockfiles', () async {
    final sdk = await _sdk(fixture, '3.41.9');
    await pubspec.writeAsString('$_manifest  local:\n    path: ../other\n');
    await _commit(repo, 'unsupported path');
    final fresh = await check([sdk]);
    expect(fresh.exitCode, 2);
    expect(fresh.cells.single.candidate.outcome, Outcome.unsupported);
    final locked = await check([sdk], mode: ResolutionMode.locked);
    expect(locked.cells.single.baseline.outcome, Outcome.unsupported);
    expect(locked.cells.single.baseline.diagnostic, contains('committed'));
  });

  test('rejects tracked symlinks before starting the solver', () async {
    final sdk = await _sdk(fixture, '3.41.9');
    final generated = Link(p.join(repo.path, '.dart_tool'));
    await generated.create(fixture.path);
    await _commit(repo, 'generated metadata link');

    final report = await check([sdk]);
    expect(report.exitCode, 2);
    expect(report.cells.single.candidate.diagnostic, contains('symbolic link'));
  });

  test(
    'checks tracked files omitted by the original sparse checkout',
    () async {
      final sdk = await _sdk(fixture, '3.41.9');
      final keep = await Directory(p.join(repo.path, 'included')).create();
      await File(p.join(keep.path, 'file.txt')).writeAsString('tracked');
      final hidden = await Directory(p.join(repo.path, 'omitted')).create();
      final link = Link(p.join(hidden.path, 'linked-file'));
      await link.create('../included/file.txt');
      await _commit(repo, 'tracked symlink outside sparse checkout');
      await _git(repo, ['sparse-checkout', 'set', 'included']);
      expect(await link.exists(), isFalse);

      final report = await check([sdk]);
      expect(report.exitCode, 2);
      expect(report.cells.single.candidate.outcome, Outcome.unsupported);
      expect(
        report.cells.single.candidate.diagnostic,
        contains('symbolic link'),
      );
      expect(await link.exists(), isFalse);
    },
  );

  test(
    'distinguishes an existing conflict from a candidate improvement',
    () async {
      final sdk = await _sdk(fixture, '3.41.9', rejectsCandidate: true);
      await pubspec.writeAsString('$_manifest  collection: any\n');
      final failing = await _commit(repo, 'dependency conflict');
      final stillFailing = await check([sdk], base: failing);
      expect(stillFailing.exitCode, 2);
      expect(stillFailing.cells.single.verdict, Verdict.alreadyFailing);

      await pubspec.writeAsString(_manifest);
      await _commit(repo, 'fix candidate');
      final fixed = await check([sdk], base: failing);
      expect(fixed.exitCode, 0);
      expect(fixed.cells.single.verdict, Verdict.improved);
    },
  );

  test('accepts a Git root whose name ends in a space', () async {
    repo = await repo.rename(p.join(fixture.path, 'app '));
    final sdk = await _sdk(fixture, '3.41.9');
    expect((await check([sdk])).exitCode, 0);
  });

  test(
    'rejects both report formats targeting the same file via a symlink',
    () async {
      final reports = await Directory(p.join(fixture.path, 'reports')).create();
      final alias = await Link(
        p.join(fixture.path, 'alias'),
      ).create(reports.path);
      final result = await Process.run(Platform.resolvedExecutable, [
        'bin/flutter_dep_matrix.dart',
        'compare',
        '--base',
        'HEAD',
        '--sdk',
        p.join(fixture.path, 'unused-sdk'),
        '--json',
        p.join(reports.path, 'nested', 'report'),
        '--markdown',
        p.join(alias.path, 'nested', 'report'),
      ]);
      expect(result.exitCode, 2);
      expect(result.stderr, contains('Use different paths'));
      expect(await reports.list().isEmpty, isTrue);
    },
  );

  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    test('CLI cleans up the solver worktree on ${signal.name}', () async {
      final ready = File(p.join(fixture.path, 'solver-started'));
      final sdk = await _sdk(fixture, '3.41.9', stall: true);
      final process = await Process.start(
        Platform.resolvedExecutable,
        [
          'bin/flutter_dep_matrix.dart',
          'compare',
          '--repo',
          repo.path,
          '--base',
          baseline,
          '--sdk',
          sdk,
        ],
        environment: {'MATRIX_FIXTURE_READY': ready.path},
      );
      final error = process.stderr.transform(utf8.decoder).join();
      final output = process.stdout.drain<void>();
      try {
        await _waitForFile(ready);
        expect(process.kill(signal), isTrue);
        expect(
          await process.exitCode.timeout(const Duration(seconds: 10)),
          128 + signal.signalNumber,
        );
        expect(await error, contains('Comparison interrupted'));
        await output;
        expect(
          (await _git(repo, [
            'worktree',
            'list',
            '--porcelain',
          ])).split('\n').where((line) => line.startsWith('worktree ')),
          hasLength(1),
        );
      } finally {
        process.kill(ProcessSignal.sigkill);
      }
    });
  }

  final flutter = Platform.environment['MATRIX_TEST_FLUTTER'];
  test(
    'real Flutter verifies a committed lockfile and rejects a stale candidate',
    () async {
      final result = await Process.run(flutter!, [
        ...ResolutionMode.fresh.arguments,
      ], workingDirectory: repo.path);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final lockedBaseline = await _commit(
        repo,
        'commit resolved lockfile',
        paths: ['pubspec.lock'],
      );
      await pubspec.writeAsString('$_manifest  args: ^2.6.0\n');
      await _commit(
        repo,
        'add dependency without refreshing lockfile',
        paths: ['pubspec.yaml'],
      );

      final report = await check(
        [flutter],
        mode: ResolutionMode.locked,
        base: lockedBaseline,
      );
      final cell = report.cells.single;
      expect(
        cell.baseline.outcome,
        Outcome.resolved,
        reason: cell.baseline.diagnostic,
      );
      expect(
        cell.candidate.outcome,
        Outcome.lockfileRejected,
        reason: cell.candidate.diagnostic,
      );
      expect(cell.verdict, Verdict.regression);
      expect(report.exitCode, 1);
    },
    skip: flutter == null
        ? 'Set MATRIX_TEST_FLUTTER for the real SDK test.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _waitForFile(File file) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    if (await file.exists()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('The fixture solver never started.');
}

Future<String> _sdk(
  Directory fixture,
  String version, {
  bool rejectsCandidate = false,
  bool stall = false,
}) async {
  final executable = File(p.join(fixture.path, 'flutter-$version'));
  await executable.writeAsString('''#!/bin/sh
if [ "\$2" = '--version' ]; then
  printf '%s\\n' '{"frameworkVersion":"$version","dartSdkVersion":"3.11.5","frameworkRevision":"abcd1234"}'
  exit 0
fi
${stall ? r'''
if [ -n "${MATRIX_FIXTURE_READY:-}" ]; then
  : > "$MATRIX_FIXTURE_READY"
fi
exec sleep 10
''' : ''}
${rejectsCandidate ? '''
if grep -q 'collection:' pubspec.yaml; then
  printf '%s\\n' 'Because matrix_fixture depends on collection, version solving failed.' >&2
  exit 1
fi
''' : ''}
cat > pubspec.lock <<'LOCK'
packages:
  flutter:
    description: flutter
    source: sdk
    version: "0.0.0"
LOCK
''');
  final chmod = await Process.run('chmod', ['+x', executable.path]);
  expect(chmod.exitCode, 0);
  return executable.path;
}

Future<String> _commit(
  Directory repo,
  String message, {
  List<String> paths = const ['.'],
}) async {
  await _git(repo, ['add', '--', ...paths]);
  await _git(repo, ['commit', '--quiet', '-m', message]);
  return _git(repo, ['rev-parse', 'HEAD']);
}

Future<String> _git(Directory repo, List<String> args) async {
  final result = await Process.run('git', [
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'commit.gpgsign=false',
    '-c',
    'user.name=Fixture',
    '-c',
    'user.email=fixture@example.invalid',
    ...args,
  ], workingDirectory: repo.path);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return (result.stdout as String).trim();
}
