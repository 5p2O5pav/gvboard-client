import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/branding.dart';

void main(List<String> args) {
  var root = Directory.current.path;
  var githubEnv = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--github-env') {
      githubEnv = true;
    } else if (arg == '--root') {
      if (i + 1 >= args.length) {
        stderr.writeln('Missing value for --root');
        exitCode = 64;
        return;
      }
      root = args[++i];
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln('''
Usage: dart run tool/apply_branding.dart [options]

Reads branding.yaml and branding/, then generates build-time resources under
build/branding/ (ignored by git).

Options:
  --root <dir>   Project root (defaults to current directory)
  --github-env   Append BRANDING_* variables to \$GITHUB_ENV
''');
      return;
    } else {
      stderr.writeln('Unknown argument: $arg');
      exitCode = 64;
      return;
    }
  }
  try {
    final applied = applyBranding(rootDir: root);
    final config = applied.branding;
    stdout.writeln(
      'Applied branding: ${config.name} '
      '${config.version}+${config.buildNumber} (${config.applicationId})',
    );
    stdout.writeln(
      'Generated: ${p.relative(config.outputDir, from: Directory(root).absolute.path)}',
    );
    if (githubEnv) {
      final envFile = Platform.environment['GITHUB_ENV'];
      if (envFile == null || envFile.isEmpty) {
        throw const BrandingException('--github-env requires GITHUB_ENV');
      }
      final values = <String, String>{
        'BRANDING_NAME': config.name,
        'BRANDING_SHORT_NAME': config.shortName,
        'BRANDING_BINARY_NAME': config.binaryName,
        'BRANDING_APPLICATION_ID': config.applicationId,
        'BRANDING_VERSION': config.version,
        'BRANDING_BUILD_NUMBER': '${config.buildNumber}',
      };
      File(envFile).writeAsStringSync(
        '${values.entries.map((entry) => '${entry.key}=${entry.value}').join('\n')}\n',
        mode: FileMode.append,
      );
      final outputFile = Platform.environment['GITHUB_OUTPUT'];
      if (outputFile != null && outputFile.isNotEmpty) {
        final outputs = <String, String>{
          'name': config.name,
          'short_name': config.shortName,
          'binary_name': config.binaryName,
          'application_id': config.applicationId,
          'version': config.version,
          'build_number': '${config.buildNumber}',
        };
        File(outputFile).writeAsStringSync(
          '${outputs.entries.map((entry) => '${entry.key}=${entry.value}').join('\n')}\n',
          mode: FileMode.append,
        );
      }
    }
  } on BrandingException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on Object catch (error) {
    stderr.writeln('Failed to apply branding: $error');
    exitCode = 1;
  }
}
