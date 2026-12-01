import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final class ComparisonInterrupted implements Exception {
  const ComparisonInterrupted(this.signal);

  final ProcessSignal signal;
}

final class Cancellation {
  final _signal = Completer<ProcessSignal>();
  ProcessSignal? _reason;

  Future<ProcessSignal> get whenInterrupted => _signal.future;

  void interrupt(ProcessSignal signal) {
    if (_signal.isCompleted) return;
    _reason = signal;
    _signal.complete(signal);
  }

  void check() {
    if (_reason case final signal?) throw ComparisonInterrupted(signal);
  }
}

final class CommandResult {
  const CommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.timedOut,
    required this.truncated,
    required this.elapsedMilliseconds,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final bool truncated;
  final int elapsedMilliseconds;

  bool get succeeded => exitCode == 0 && !timedOut;
}

Future<CommandResult> runCommand(
  String executable,
  List<String> arguments, {
  required String directory,
  required Duration timeout,
  Map<String, String>? environment,
  Cancellation? cancellation,
}) async {
  cancellation?.check();
  final stopwatch = Stopwatch()..start();
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: directory,
    environment: environment,
    includeParentEnvironment: environment == null,
  );
  final output = _Output();
  final errors = _Output();
  final stdoutSubscription = process.stdout.listen(output.add);
  final stderrSubscription = process.stderr.listen(errors.add);

  var timedOut = false;
  var code = -1;
  try {
    final completion = Future.wait<void>([
      process.exitCode.then((value) => code = value),
      process.stdin.close(),
      stdoutSubscription.asFuture<void>(),
      stderrSubscription.asFuture<void>(),
    ], eagerError: true);
    final wait = cancellation == null
        ? completion
        : Future.any<void>([
            completion,
            cancellation.whenInterrupted.then<void>(
              (signal) => throw ComparisonInterrupted(signal),
            ),
          ]);
    await wait.timeout(timeout);
    cancellation?.check();
  } on TimeoutException {
    timedOut = true;
    await _terminate(process);
  } catch (_) {
    await _terminate(process);
    rethrow;
  } finally {
    await Future.wait([
      stdoutSubscription.cancel(),
      stderrSubscription.cancel(),
    ]);
  }
  return CommandResult(
    exitCode: code,
    stdout: output.text,
    stderr: errors.text,
    timedOut: timedOut,
    truncated: output.truncated || errors.truncated,
    elapsedMilliseconds: stopwatch.elapsedMilliseconds,
  );
}

Future<void> _terminate(Process process) async {
  // Bound cleanup even if a child ignores SIGTERM or holds a pipe open.
  const grace = Duration(seconds: 1);
  final exited = process.exitCode.then((_) => true);
  process.kill();
  if (await exited.timeout(grace, onTimeout: () => false)) return;
  process.kill(ProcessSignal.sigkill);
  await exited.timeout(grace, onTimeout: () => false);
}

final class _Output {
  static const _limit = 256 * 1024;

  final _buffer = BytesBuilder(copy: false);
  bool truncated = false;

  void add(List<int> bytes) {
    final remaining = _limit - _buffer.length;
    if (bytes.length > remaining) truncated = true;
    if (remaining <= 0) return;
    _buffer.add(
      bytes.length <= remaining ? bytes : bytes.sublist(0, remaining),
    );
  }

  String get text => utf8.decode(_buffer.toBytes(), allowMalformed: true);
}
