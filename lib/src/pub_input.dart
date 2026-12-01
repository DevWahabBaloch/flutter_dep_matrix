import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'report.dart';

const publicRegistry = 'https://pub.dev';
const _maxPubFileBytes = 2 * 1024 * 1024;
const _supportedHostedUrls = {
  publicRegistry,
  '$publicRegistry/',
  'https://pub.dartlang.org',
  'https://pub.dartlang.org/',
};

final class PubInput {
  PubInput._(this._lockfile, this._originalDigest);

  final File _lockfile;
  final String? _originalDigest;

  static Future<PubInput> prepare(String directory, ResolutionMode mode) async {
    await for (final entity in Directory(
      directory,
    ).list(recursive: true, followLinks: false)) {
      if (entity is Link) {
        throw const UnsupportedPubInput(
          'A tracked symbolic link is outside the supported checkout layout.',
        );
      }
    }

    final manifest = await _readYaml(File(p.join(directory, 'pubspec.yaml')));
    if (manifest.containsKey('workspace') ||
        manifest.containsKey('resolution')) {
      throw const UnsupportedPubInput('Pub workspaces are outside this MVP.');
    }
    if (manifest.containsKey('dependency_overrides') ||
        await File(p.join(directory, 'pubspec_overrides.yaml')).exists()) {
      throw const UnsupportedPubInput(
        'Dependency overrides are outside this MVP.',
      );
    }

    var usesFlutter = false;
    for (final key in ['dependencies', 'dev_dependencies']) {
      final dependencies = manifest[key];
      if (dependencies == null) continue;
      if (dependencies is! YamlMap) {
        throw const UnsupportedPubInput(
          'Dependency declarations must be YAML maps.',
        );
      }
      for (final value in dependencies.values) {
        if (value == null || value is String || value is num) continue;
        if (value is YamlMap &&
            value['sdk'] == 'flutter' &&
            value.keys.every((key) => key == 'sdk' || key == 'version')) {
          usesFlutter = true;
          continue;
        }
        throw const UnsupportedPubInput(
          'Only ordinary pub.dev dependencies and Flutter SDK dependencies '
          'are supported.',
        );
      }
    }
    if (!usesFlutter) {
      throw const UnsupportedPubInput(
        'The root pubspec must use the Flutter SDK.',
      );
    }
    for (final name in [
      '.dart_tool',
      '.packages',
      '.flutter-plugins',
      '.flutter-plugins-dependencies',
    ]) {
      if (await FileSystemEntity.type(p.join(directory, name)) !=
          FileSystemEntityType.notFound) {
        throw const UnsupportedPubInput(
          'The checkout contains tracked Pub or Flutter generated metadata.',
        );
      }
    }

    final lockfile = File(p.join(directory, pubLockfileName));
    if (mode == ResolutionMode.fresh) {
      if (await lockfile.exists()) await lockfile.delete();
      return PubInput._(lockfile, null);
    }
    if (!await lockfile.exists()) {
      throw const UnsupportedPubInput(
        'Locked mode requires a committed pubspec.lock.',
      );
    }
    final bytes = await _boundedBytes(lockfile);
    _packages(_parseYaml(bytes));
    return PubInput._(lockfile, sha256.convert(bytes).toString());
  }

  Future<Resolution> resolved(int elapsedMilliseconds) async {
    final bytes = await _boundedBytes(_lockfile);
    final digest = sha256.convert(bytes).toString();
    if (_originalDigest != null && digest != _originalDigest) {
      return Resolution(
        Outcome.toolFailure,
        diagnostic: 'Pub changed the lockfile during locked verification.',
        elapsedMilliseconds: elapsedMilliseconds,
      );
    }
    return Resolution(
      Outcome.resolved,
      lockfileSha256: digest,
      elapsedMilliseconds: elapsedMilliseconds,
      packages: _packages(_parseYaml(bytes)),
    );
  }
}

final _packageName = RegExp(r'^[a-z_][a-z0-9_]*$');
final _packageVersion = RegExp(
  r'^\d+\.\d+\.\d+(?:-[A-Za-z0-9.-]+)?(?:\+[A-Za-z0-9.-]+)?$',
);

Map<String, String> _packages(YamlMap lockfile) {
  final packages = lockfile['packages'];
  if (packages is! YamlMap) {
    throw const UnsupportedPubInput('The lockfile has no valid packages map.');
  }
  final versions = <String, String>{};
  for (final MapEntry(:key, :value) in packages.entries) {
    if (key is! String || !_packageName.hasMatch(key) || value is! YamlMap) {
      throw const UnsupportedPubInput(
        'The lockfile contains an invalid package entry.',
      );
    }
    final version = value['version'];
    if (version is! String || !_packageVersion.hasMatch(version)) {
      throw const UnsupportedPubInput(
        'The lockfile contains an invalid package version.',
      );
    }
    final source = value['source'];
    final description = value['description'];
    final hostedOnPubDev =
        description is YamlMap &&
        _supportedHostedUrls.contains(description['url']);
    if (source != 'sdk' && (source != 'hosted' || !hostedOnPubDev)) {
      throw const UnsupportedPubInput(
        'The resolved lockfile contains a non-public dependency source.',
      );
    }
    versions[key] = version;
  }
  return {
    for (final key in versions.keys.toList()..sort()) key: versions[key]!,
  };
}

Future<YamlMap> _readYaml(File file) async {
  if (!await file.exists()) {
    throw const UnsupportedPubInput(
      'A root pubspec.yaml is required on both refs.',
    );
  }
  return _parseYaml(await _boundedBytes(file));
}

Future<List<int>> _boundedBytes(File file) async {
  final bytes = await file
      .openRead(0, _maxPubFileBytes + 1)
      .fold(BytesBuilder(copy: false), (buffer, chunk) => buffer..add(chunk));
  if (bytes.length > _maxPubFileBytes) {
    throw const UnsupportedPubInput(
      'A Pub input or output file exceeds 2 MiB.',
    );
  }
  return bytes.takeBytes();
}

YamlMap _parseYaml(List<int> bytes) {
  try {
    final document = loadYaml(utf8.decode(bytes));
    if (document is YamlMap) return document;
  } on YamlException {
    throw const UnsupportedPubInput(
      'A Pub input or output file is not valid YAML.',
    );
  } on FormatException {
    throw const UnsupportedPubInput(
      'A Pub input or output file is not valid UTF-8.',
    );
  }
  throw const UnsupportedPubInput(
    'A Pub input or output file is not a YAML map.',
  );
}

final class UnsupportedPubInput implements Exception {
  const UnsupportedPubInput(this.message);

  final String message;
}
