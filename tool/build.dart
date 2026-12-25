import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/branding.dart';

Future<void> main(List<String> args) async {
  const usage = '''
Usage: dart run tool/build.dart <android|windows|linux> [extra flutter build args...]

Applies branding.yaml and branding/ first, then runs `flutter build` with the
matching version, build number, and compile-time branding defines.
Set GVBOARD_OSS_KEY in the environment to inject the OSS decryption key.
''';
  if (args.isEmpty || args.first == '--help' || args.first == '-h') {
    stdout.writeln(usage);
    if (args.isEmpty) exitCode = 64;
    return;
  }
  final platform = args.first;
  final target = switch (platform) {
    'android' => 'apk',
    'windows' => 'windows',
    'linux' => 'linux',
    _ => null,
  };
  if (target == null) {
    stderr.writeln('Unknown platform: $platform');
    stderr.writeln(usage);
    exitCode = 64;
    return;
  }
  final root = Directory.current.path;
  late final AppliedBranding applied;
  try {
    applied = applyBranding(rootDir: root);
  } on BrandingException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
    return;
  }
  final config = applied.branding;
  final definesFile = p.relative(applied.dartDefinesPath, from: root);
  final argsForFlutter = <String>[
    'build',
    target,
    '--release',
    '--build-name',
    config.version,
    '--build-number',
    '${config.buildNumber}',
    '--dart-define-from-file=$definesFile',
    if (platform == 'android') '--split-per-abi',
  ];
  final ossKey = Platform.environment['GVBOARD_OSS_KEY']?.trim();
  if (ossKey != null && ossKey.isNotEmpty) {
    argsForFlutter.add('--dart-define=GVBOARD_OSS_KEY=$ossKey');
  }
  argsForFlutter.addAll(args.skip(1));
  final flutter = Platform.environment['FLUTTER'] ?? 'flutter';
  stdout.writeln(
    'Building $platform for ${config.name} '
    '${config.version}+${config.buildNumber}...',
  );
  try {
    final process = await Process.start(
      flutter,
      argsForFlutter,
      workingDirectory: root,
      runInShell: Platform.isWindows,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
  } on ProcessException catch (error) {
    stderr.writeln('Failed to run $flutter: ${error.message}');
    exitCode = 1;
  }
}
