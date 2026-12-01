import 'dart:io';

import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final flutterPaths = args.isNotEmpty ? args : await _findFlutter();
  if (flutterPaths.isEmpty) {
    stderr.writeln('Pass an installed Flutter executable to the demo.');
    exitCode = 2;
    return;
  }
  final packageRoot = Directory.current.path;
  final fixture = await Directory.systemTemp.createTemp('dep_matrix_demo_');
  try {
    await _git(fixture.path, ['init', '--quiet']);
    final pubspec = File(p.join(fixture.path, 'pubspec.yaml'));

    await pubspec.writeAsString(_manifest(''));
    final baseline = await _commit(fixture.path, 'Baseline');
    await pubspec.writeAsString(_manifest('  collection: 1.18.0\n'));
    final broken = await _commit(
      fixture.path,
      'Require incompatible collection',
    );
    await pubspec.writeAsString(_manifest('  collection: any\n'));
    final fixed = await _commit(fixture.path, 'Accept SDK collection pin');

    Future<int> compare(
      String description,
      String revision,
      String name,
    ) async {
      stdout.writeln('\n$description\n');
      final process = await Process.start(
        Platform.resolvedExecutable,
        [
          'run',
          'bin/flutter_dep_matrix.dart',
          'compare',
          '--repo',
          fixture.path,
          '--base',
          baseline,
          '--candidate',
          revision,
          for (final path in flutterPaths) ...['--sdk', p.absolute(path)],
          '--json',
          p.join('build', 'demo', '$name.json'),
          '--markdown',
          p.join('build', 'demo', '$name.md'),
          '--quiet',
        ],
        workingDirectory: packageRoot,
        mode: ProcessStartMode.inheritStdio,
      );
      return process.exitCode;
    }

    final brokenCode = await compare('Dependency regression', broken, 'broken');
    final fixedCode = await compare('After the fix', fixed, 'fixed');
    if (brokenCode != 1 || fixedCode != 0) {
      stderr.writeln('Unexpected demo results: $brokenCode and $fixedCode.');
      exitCode = 2;
    } else {
      stdout.writeln('Demo verified. Reports are in build/demo/.');
    }
  } on ProcessException catch (error) {
    stderr.writeln('Demo command failed: ${error.message}');
    exitCode = 2;
  } finally {
    await fixture.delete(recursive: true);
  }
}

String _manifest(String dependency) =>
    '''
name: checkout_demo
publish_to: none
environment:
  sdk: '>=3.8.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
$dependency
dev_dependencies:
  flutter_test:
    sdk: flutter
''';

Future<List<String>> _findFlutter() async {
  final dart = await File(Platform.resolvedExecutable).resolveSymbolicLinks();
  final sibling = p.normalize(
    p.join(p.dirname(dart), '..', '..', '..', 'flutter'),
  );
  if (await File(sibling).exists()) return [sibling];
  for (final directory in (Platform.environment['PATH'] ?? '').split(':')) {
    if (directory.isEmpty) continue;
    final executable = p.join(directory, 'flutter');
    if (await File(executable).exists()) return [executable];
  }
  return [];
}

Future<String> _commit(String directory, String summary) async {
  await _git(directory, ['add', 'pubspec.yaml']);
  await _git(directory, ['commit', '--quiet', '-m', summary]);
  return _git(directory, ['rev-parse', 'HEAD']);
}

Future<String> _git(String directory, List<String> arguments) async {
  final result = await Process.run('git', [
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'commit.gpgsign=false',
    '-c',
    'user.name=Flutter Dependency Matrix Demo',
    '-c',
    'user.email=demo@example.invalid',
    ...arguments,
  ], workingDirectory: directory);
  if (result.exitCode != 0) {
    throw ProcessException(
      'git',
      arguments,
      result.stderr.toString().trim(),
      result.exitCode,
    );
  }
  return result.stdout.toString().trim();
}
