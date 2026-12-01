import 'dart:io';

import 'package:path/path.dart' as p;

import 'process_runner.dart';

final class MatrixException implements Exception {
  const MatrixException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class GitRepository {
  GitRepository._(this.root);

  static const _timeout = Duration(seconds: 30);
  final String root;

  static Future<GitRepository> open(String directory) async {
    final result = await _git(directory, ['rev-parse', '--show-prefix']);
    if (!result.succeeded || result.truncated) {
      throw const MatrixException(
        'Set --repo to the root of a Git repository.',
      );
    }
    if (result.stdout != '\n') {
      throw const MatrixException('Set --repo to the Git repository root.');
    }
    return GitRepository._(await Directory(directory).resolveSymbolicLinks());
  }

  Future<String> commit(String ref) async {
    final result = await _git(root, [
      'rev-parse',
      '--verify',
      '--end-of-options',
      '$ref^{commit}',
    ]);
    final commit = result.stdout.trim();
    if (!result.succeeded ||
        !RegExp(r'^(?:[a-f0-9]{40}|[a-f0-9]{64})$').hasMatch(commit)) {
      throw const MatrixException(
        'Could not resolve a baseline or candidate Git ref to a commit. '
        'Check the provided refs and fetch the base commit in shallow CI clones.',
      );
    }
    return commit;
  }

  Future<T> withSnapshot<T>(
    String commit,
    Future<T> Function(String directory) operation,
  ) async {
    final temp = await Directory.systemTemp.createTemp('flutter_dep_matrix_');
    final checkout = p.join(await temp.resolveSymbolicLinks(), 'checkout');
    var created = false;
    Object? operationError;
    try {
      final result = await _git(root, [
        // Compare complete commits even if the caller uses a sparse checkout.
        '-c',
        'core.sparseCheckout=false',
        '-c',
        'core.sparseCheckoutCone=false',
        '-c',
        'core.symlinks=true',
        'worktree',
        'add',
        '--detach',
        '--quiet',
        checkout,
        commit,
      ]);
      if (!result.succeeded) {
        throw MatrixException(
          'Git could not create a temporary worktree for ${commit.substring(0, 12)}.',
        );
      }
      created = true;
      return await operation(checkout);
    } catch (error) {
      operationError = error;
      rethrow;
    } finally {
      try {
        await _cleanSnapshot(temp, checkout, created);
      } on MatrixException catch (cleanup) {
        if (operationError case final error?) {
          final detail = switch (error) {
            MatrixException(:final message) => message,
            ComparisonInterrupted(:final signal) =>
              'Comparison interrupted by ${signal.name}.',
            _ => 'Comparison also failed with ${error.runtimeType}.',
          };
          throw MatrixException('$detail\n${cleanup.message}');
        }
        rethrow;
      }
    }
  }

  Future<void> _cleanSnapshot(
    Directory temp,
    String checkout,
    bool created,
  ) async {
    try {
      if (created || await _isRegistered(checkout)) {
        final result = await _git(root, [
          'worktree',
          'remove',
          '--force',
          checkout,
        ]);
        if (!result.succeeded) throw _cleanupError(checkout);
      }
      if (await temp.exists()) await temp.delete(recursive: true);
    } on IOException {
      throw _cleanupError(checkout);
    }
  }

  Future<bool> _isRegistered(String checkout) async {
    final result = await _git(root, ['worktree', 'list', '--porcelain', '-z']);
    if (!result.succeeded || result.truncated) throw _cleanupError(checkout);
    return result.stdout.split('\x00').contains('worktree $checkout');
  }

  MatrixException _cleanupError(String checkout) => MatrixException(
    'Could not clean up the temporary worktree at $checkout. '
    'From the repository, check git worktree list and use '
    'git worktree remove --force for that temporary worktree if registered.',
  );

  static Future<CommandResult> _git(String directory, List<String> args) {
    final env = Map.of(Platform.environment)
      ..removeWhere((key, _) => key.startsWith('GIT_'));
    return runCommand(
      'git',
      ['-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', ...args],
      directory: directory,
      environment: env,
      timeout: _timeout,
    );
  }
}
