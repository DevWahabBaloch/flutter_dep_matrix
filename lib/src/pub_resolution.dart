import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'process_runner.dart';
import 'pub_diagnostics.dart';
import 'pub_input.dart';
import 'report.dart';

Future<SdkIdentity?> readSdkIdentity(
  String executable,
  String directory,
  Duration timeout, {
  Cancellation? cancellation,
}) async {
  final result = await runCommand(
    executable,
    ['--suppress-analytics', '--version', '--machine'],
    directory: directory,
    timeout: timeout,
    environment: _pubEnvironment(),
    cancellation: cancellation,
  );
  if (!result.succeeded || result.truncated) return null;
  try {
    final data = jsonDecode(result.stdout);
    if (data is! Map<String, Object?>) return null;
    final flutter = data['frameworkVersion'];
    final dart = data['dartSdkVersion'];
    final revision = data['frameworkRevision'];
    if (flutter is String &&
        dart is String &&
        _isVersion(flutter) &&
        _isVersion(dart) &&
        revision is String &&
        RegExp(r'^[0-9a-f]{7,64}$').hasMatch(revision)) {
      return SdkIdentity(flutter, dart, revision);
    }
  } on FormatException {
    return null;
  }
  return null;
}

bool _isVersion(String value) =>
    RegExp(r'^\d+\.\d+\.\d+(?:[+-][A-Za-z0-9.+-]+)?$').hasMatch(value);

Future<Resolution> resolvePub(
  String sdk,
  String checkout,
  ResolutionMode mode,
  Duration timeout, {
  Cancellation? cancellation,
}) async {
  cancellation?.check();
  final PubInput input;
  try {
    input = await PubInput.prepare(checkout, mode);
  } on UnsupportedPubInput catch (error) {
    return Resolution(Outcome.unsupported, diagnostic: error.message);
  } on FileSystemException {
    return Resolution(
      Outcome.toolFailure,
      diagnostic: 'Could not prepare the temporary checkout.',
    );
  }

  try {
    final result = await runCommand(
      sdk,
      mode.arguments,
      directory: checkout,
      timeout: timeout,
      environment: _pubEnvironment(),
      cancellation: cancellation,
    );
    if (result.succeeded) {
      return await input.resolved(result.elapsedMilliseconds);
    }
    return classifyPubFailure(result, mode, [
      checkout,
      p.dirname(p.dirname(sdk)),
      ?Platform.environment['HOME'],
    ]);
  } on UnsupportedPubInput catch (error) {
    return Resolution(Outcome.unsupported, diagnostic: error.message);
  } on FileSystemException {
    return Resolution(
      Outcome.toolFailure,
      diagnostic: 'Could not read the resolver output files.',
    );
  } on ProcessException {
    return Resolution(
      Outcome.toolFailure,
      diagnostic: 'Could not start the selected Flutter executable.',
    );
  } on IOException {
    return Resolution(
      Outcome.toolFailure,
      diagnostic: 'Could not capture output from the selected Flutter SDK.',
    );
  }
}

Map<String, String> _pubEnvironment() => Map.of(Platform.environment)
  ..remove('FLUTTER_ROOT')
  ..['PUB_HOSTED_URL'] = publicRegistry
  ..['CI'] = 'true';
