import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'png.dart';

class BrandingException implements Exception {
  const BrandingException(this.message);

  final String message;

  @override
  String toString() => 'BrandingException: $message';
}

class BuildSettings {
  const BuildSettings({required this.bundleFallbackOss});

  final bool bundleFallbackOss;

  static BuildSettings load(String rootDir) {
    final file = File(p.join(rootDir, 'build_config.yaml'));
    if (!file.existsSync()) {
      return const BuildSettings(bundleFallbackOss: true);
    }
    final raw = loadYaml(file.readAsStringSync());
    if (raw is! YamlMap) {
      throw const BrandingException('build_config.yaml 必须是 YAML 对象');
    }
    final value = raw['bundle_fallback_oss'];
    if (value == null) return const BuildSettings(bundleFallbackOss: true);
    if (value is! bool) {
      throw const BrandingException(
        'build_config.yaml 的 bundle_fallback_oss 必须是 true/false',
      );
    }
    return BuildSettings(bundleFallbackOss: value);
  }
}

class BrandingConfig {
  const BrandingConfig({
    required this.rootDir,
    required this.name,
    required this.shortName,
    required this.binaryName,
    required this.applicationId,
    required this.version,
    required this.buildNumber,
    required this.websiteUrl,
    required this.customerServiceUrl,
    required this.ossUrls,
    required this.fallbackApiUrls,
  });

  final String rootDir;
  final String name;
  final String shortName;
  final String binaryName;
  final String applicationId;
  final String version;
  final int buildNumber;
  final String websiteUrl;
  final String customerServiceUrl;
  final List<String> ossUrls;
  final List<String> fallbackApiUrls;

  String get assetsDir => p.join(rootDir, 'branding');
  String get appIconPath => p.join(assetsDir, 'app_icon.png');
  String get tvBannerPath => p.join(assetsDir, 'tv_banner.png');
  String get outputDir => p.join(rootDir, 'build', 'branding');
  String get dartDefinesPath => p.join(outputDir, 'dart_defines.json');

  static BrandingConfig load(String rootDir) {
    final root = Directory(rootDir).absolute.path;
    final file = File(p.join(root, 'branding.yaml'));
    if (!file.existsSync()) {
      throw BrandingException('找不到配置文件：${file.path}');
    }
    final raw = loadYaml(file.readAsStringSync());
    if (raw is! YamlMap) {
      throw const BrandingException('branding.yaml 必须是 YAML 对象');
    }
    final name = _requiredText(raw, 'name');
    final shortName = _optionalText(raw, 'short_name') ?? name;
    final binaryName = _requiredText(raw, 'binary_name');
    final applicationId = _requiredText(raw, 'application_id');
    final version = _requiredText(raw, 'version');
    final buildNumber = _parseBuildNumber(raw['build_number']);
    final websiteUrl = _requiredText(raw, 'website_url');
    final customerServiceUrl = _requiredText(raw, 'customer_service_url');
    final ossUrls = _parseStringList(raw, 'oss_urls');
    if (ossUrls.isEmpty) {
      throw const BrandingException('branding.yaml 缺少字段或为空：oss_urls');
    }
    final fallbackApiUrls = _parseStringList(raw, 'fallback_api_urls');

    _validateDisplayText('name', name);
    _validateDisplayText('short_name', shortName);
    _validateBinaryName(binaryName);
    if (!RegExp(
      r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$',
    ).hasMatch(applicationId)) {
      throw BrandingException(
        'application_id 格式无效：$applicationId（示例：com.example.client）',
      );
    }
    if (!RegExp(r'^\d+(\.\d+){1,3}$').hasMatch(version)) {
      throw BrandingException('version 格式无效：$version（示例：1.0.0）');
    }
    _validateUrl('website_url', websiteUrl);
    _validateUrl('customer_service_url', customerServiceUrl);
    for (final url in ossUrls) {
      _validateUrl('oss_urls', url);
    }
    for (final url in fallbackApiUrls) {
      _validateUrl('fallback_api_urls', url);
    }

    final config = BrandingConfig(
      rootDir: root,
      name: name,
      shortName: shortName,
      binaryName: binaryName,
      applicationId: applicationId,
      version: version,
      buildNumber: buildNumber,
      websiteUrl: websiteUrl,
      customerServiceUrl: customerServiceUrl,
      ossUrls: ossUrls,
      fallbackApiUrls: fallbackApiUrls,
    );
    config._validateAssets();
    return config;
  }

  void _validateAssets() {
    final icon = File(appIconPath);
    if (!icon.existsSync()) {
      throw BrandingException(
        '缺少应用图标源文件：${p.relative(appIconPath, from: rootDir)}',
      );
    }
    try {
      decodePng(icon.readAsBytesSync());
    } on Object {
      throw BrandingException(
        '无法解析应用图标：${p.relative(appIconPath, from: rootDir)}',
      );
    }
    final banner = File(tvBannerPath);
    if (banner.existsSync()) {
      try {
        decodePng(banner.readAsBytesSync());
      } on Object {
        throw BrandingException(
          '无法解析 Android TV 横幅：${p.relative(tvBannerPath, from: rootDir)}',
        );
      }
    }
    final required = <String>[
      for (final state in [1, 2, 3, 4])
        p.join(assetsDir, 'tray', 'windows', 'status_$state.ico'),
      for (final state in [1, 2, 3, 4])
        p.join(assetsDir, 'tray', 'unix', 'status_$state.png'),
      p.join(assetsDir, 'tray', 'macos', 'status_1.png'),
      p.join(assetsDir, 'tray', 'macos', 'status_4.png'),
    ];
    for (final path in required) {
      if (!File(path).existsSync()) {
        throw BrandingException('缺少托盘图标：${p.relative(path, from: rootDir)}');
      }
    }
  }
}

class AppliedBranding {
  const AppliedBranding({
    required this.branding,
    required this.build,
    required this.dartDefinesPath,
  });

  final BrandingConfig branding;
  final BuildSettings build;
  final String dartDefinesPath;
}

AppliedBranding applyBranding({required String rootDir}) {
  final branding = BrandingConfig.load(rootDir);
  final build = BuildSettings.load(rootDir);
  if (build.bundleFallbackOss && branding.fallbackApiUrls.isEmpty) {
    throw const BrandingException(
      'build_config.yaml 启用了 bundle_fallback_oss，但 branding.yaml 的 fallback_api_urls 为空',
    );
  }
  final output = Directory(branding.outputDir);
  if (output.existsSync()) {
    output.deleteSync(recursive: true);
  }
  output.createSync(recursive: true);

  final appIcon = decodePng(File(branding.appIconPath).readAsBytesSync());
  final banner = _loadBanner(branding, appIcon);
  _syncWindowsBinaryName(branding);
  _writeDartDefines(branding, build, appIcon);
  _writeAndroid(branding, appIcon, banner);
  _writeWindows(branding, appIcon);
  _writeLinux(branding);
  _writePackaging(branding);
  return AppliedBranding(
    branding: branding,
    build: build,
    dartDefinesPath: branding.dartDefinesPath,
  );
}

/// Flutter's Windows tooling reads the first literal `set(BINARY_NAME "...")`
/// in windows/CMakeLists.txt to locate the executable for `flutter run`.
/// Keep that tool-facing default in sync with branding.yaml; CMake still
/// overrides BINARY_NAME later from the generated branding.cmake.
void _syncWindowsBinaryName(BrandingConfig branding) {
  final file = File(p.join(branding.rootDir, 'windows', 'CMakeLists.txt'));
  if (!file.existsSync()) return;
  final source = file.readAsStringSync();
  final pattern = RegExp(
    r'^set\(BINARY_NAME "(?!\$)([^"]*)"\)([ \t]*\r?)$',
    multiLine: true,
  );
  final updated = source.replaceFirstMapped(
    pattern,
    (match) => 'set(BINARY_NAME "${branding.binaryName}")${match[2]}',
  );
  if (updated != source) {
    file.writeAsStringSync(updated);
  }
}

String _requiredText(YamlMap map, String key) {
  final value = _optionalText(map, key);
  if (value == null || value.isEmpty) {
    throw BrandingException('branding.yaml 缺少字段：$key');
  }
  return value;
}

String? _optionalText(YamlMap map, String key) {
  final value = map[key];
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

int _parseBuildNumber(Object? value) {
  final text = value?.toString().trim() ?? '';
  final parsed = int.tryParse(text);
  if (parsed == null || parsed <= 0) {
    throw BrandingException('build_number 必须是正整数：$text');
  }
  return parsed;
}

List<String> _parseStringList(YamlMap map, String key) {
  final value = map[key];
  if (value == null) return const [];
  if (value is! YamlList) {
    throw BrandingException('branding.yaml 的 $key 必须是列表');
  }
  return [
    for (final item in value)
      if (item != null && item.toString().trim().isNotEmpty)
        item.toString().trim(),
  ];
}

void _validateDisplayText(String field, String value) {
  if (value.contains(RegExp(r'[\r\n"\\]'))) {
    throw BrandingException('$field 不能包含换行、双引号或反斜杠：$value');
  }
}

void _validateBinaryName(String value) {
  if (value.toLowerCase().endsWith('.exe')) {
    throw BrandingException('binary_name 不要包含 .exe：$value');
  }
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9 ._-]*$').hasMatch(value) ||
      value.endsWith('.') ||
      value.endsWith(' ')) {
    throw BrandingException(
      'binary_name 只能包含字母、数字、空格、点、下划线和短横线，且不能以空格或点结尾：$value',
    );
  }
}

void _validateUrl(String field, String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      value.contains(RegExp(r'\s'))) {
    throw BrandingException('$field 必须是有效的 HTTPS 地址：$value');
  }
}

RasterImage _loadBanner(BrandingConfig branding, RasterImage icon) {
  final file = File(branding.tvBannerPath);
  if (file.existsSync()) {
    return resizeExact(decodePng(file.readAsBytesSync()), 320, 180);
  }
  final canvas = RasterImage.blank(320, 180);
  const size = 140;
  final resized = _square(icon, size);
  compositeOver(canvas, resized, (320 - size) ~/ 2, (180 - size) ~/ 2);
  return canvas;
}

RasterImage _square(RasterImage source, int size) => resizeSquare(source, size);

void _writeDartDefines(
  BrandingConfig branding,
  BuildSettings build,
  RasterImage icon,
) {
  final apiUrlsEncoded = base64Encode(
    utf8.encode(jsonEncode(branding.fallbackApiUrls)),
  );
  final ossUrlsEncoded = base64Encode(
    utf8.encode(jsonEncode(branding.ossUrls)),
  );
  final defines = <String, String>{
    'CLIENT_NAME': branding.name,
    'CLIENT_SHORT_NAME': branding.shortName,
    'CLIENT_APPLICATION_ID': branding.applicationId,
    'CLIENT_WEBSITE_URL': branding.websiteUrl,
    'CLIENT_CUSTOMER_SERVICE_URL': branding.customerServiceUrl,
    'CLIENT_OSS_URLS': ossUrlsEncoded,
    'CLIENT_FALLBACK_API_URLS': apiUrlsEncoded,
    'CLIENT_BUNDLE_FALLBACK_OSS': build.bundleFallbackOss.toString(),
    'GVBOARD_DEDICATED_CLIENT': 'true',
  };
  File(branding.dartDefinesPath).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(defines)}\n',
  );
  _writeAndroidProperties(branding);
  // Keep the icon dimensions check referenced so malformed decoded images fail
  // before any platform files are written.
  if (icon.width <= 0 || icon.height <= 0) {
    throw const BrandingException('品牌图标尺寸无效');
  }
}

void _writeAndroidProperties(BrandingConfig branding) {
  final file = File(p.join(branding.outputDir, 'android.properties'));
  final buffer = StringBuffer()
    ..writeln('application.id=${_propertiesEscape(branding.applicationId)}')
    ..writeln('client.name=${_propertiesEscape(branding.name)}')
    ..writeln(
      'client.debug.name=${_propertiesEscape('${branding.name} Debug')}',
    );
  file.writeAsStringSync(buffer.toString());
}

String _propertiesEscape(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    if (rune == 0x5c) {
      buffer.write(r'\\');
    } else if (rune == 0x0a) {
      buffer.write(r'\n');
    } else if (rune == 0x0d) {
      buffer.write(r'\r');
    } else if (rune == 0x20 ||
        rune == 0x3a ||
        rune == 0x3d ||
        rune == 0x23 ||
        rune == 0x21) {
      buffer.write('\\${String.fromCharCode(rune)}');
    } else if (rune < 0x20 || rune > 0x7e) {
      for (final unit in String.fromCharCode(rune).codeUnits) {
        buffer.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
      }
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

void _writeAndroid(
  BrandingConfig branding,
  RasterImage icon,
  RasterImage banner,
) {
  final res = Directory(p.join(branding.outputDir, 'android', 'res'));
  res.createSync(recursive: true);
  const densities = {
    'mdpi': 1.0,
    'hdpi': 1.5,
    'xhdpi': 2.0,
    'xxhdpi': 3.0,
    'xxxhdpi': 4.0,
  };
  for (final entry in densities.entries) {
    final density = entry.key;
    final scale = entry.value;
    _writePng(
      p.join(res.path, 'mipmap-$density', 'ic_launcher.png'),
      _square(icon, (48 * scale).round()),
    );
    _writePng(
      p.join(res.path, 'mipmap-$density', 'ic_launcher_round.png'),
      _square(icon, (48 * scale).round()),
    );
    _writePng(
      p.join(res.path, 'drawable-$density', 'ic_launcher_foreground.png'),
      _square(icon, (108 * scale).round()),
    );
    _writePng(
      p.join(res.path, 'drawable-$density', 'ic_launcher_foreground_tv.png'),
      _square(icon, (108 * scale).round()),
    );
    const tvSizes = {
      'mdpi': 80,
      'hdpi': 120,
      'xhdpi': 160,
      'xxhdpi': 240,
      'xxxhdpi': 320,
    };
    _writePng(
      p.join(res.path, 'mipmap-television-$density', 'ic_launcher.png'),
      _square(icon, tvSizes[density]!),
    );
  }
  _writePng(p.join(res.path, 'mipmap-xhdpi', 'ic_banner.png'), banner);
  const adaptiveIcon = '''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@drawable/ic_launcher_foreground"/>
</adaptive-icon>
''';
  for (final name in ['ic_launcher.xml', 'ic_launcher_round.xml']) {
    File(p.join(res.path, 'mipmap-anydpi-v26', name))
      ..createSync(recursive: true)
      ..writeAsStringSync(adaptiveIcon);
  }
}

void _writeWindows(BrandingConfig branding, RasterImage icon) {
  final dir = Directory(p.join(branding.outputDir, 'windows'));
  dir.createSync(recursive: true);
  final iconFile = File(p.join(dir.path, 'app_icon.ico'));
  iconFile.writeAsBytesSync(
    _encodeIco([
      for (final size in [16, 24, 32, 48, 64, 128, 256])
        (size: size, png: encodePng(_square(icon, size))),
    ]),
  );
  _writeBrandingCmake(branding, iconFile.path);
}

void _writeLinux(BrandingConfig branding) {
  final dir = Directory(p.join(branding.outputDir, 'linux'));
  dir.createSync(recursive: true);
  final header = File(p.join(dir.path, 'branding_config.h'));
  header.writeAsStringSync('''#pragma once

#define CLIENT_DISPLAY_NAME "${_cEscape(branding.name)}"
''');
  if (!File(p.join(branding.outputDir, 'branding.cmake')).existsSync()) {
    _writeBrandingCmake(branding, null);
  }
}

void _writeBrandingCmake(BrandingConfig branding, String? windowsIcon) {
  final file = File(p.join(branding.outputDir, 'branding.cmake'));
  final icon =
      windowsIcon ?? p.join(branding.outputDir, 'windows', 'app_icon.ico');
  final iconPath = _cmakeEscape(icon.replaceAll('\\', '/'));
  final buffer = StringBuffer()
    ..writeln('# Generated from branding.yaml. Do not edit.')
    ..writeln('set(BRANDING_NAME "${_cmakeEscape(branding.name)}")')
    ..writeln(
      'set(BRANDING_BINARY_NAME "${_cmakeEscape(branding.binaryName)}")',
    )
    ..writeln(
      'set(BRANDING_APPLICATION_ID "${_cmakeEscape(branding.applicationId)}")',
    )
    ..writeln('set(BRANDING_VERSION "${_cmakeEscape(branding.version)}")')
    ..writeln('set(BRANDING_BUILD_NUMBER "${branding.buildNumber}")')
    ..writeln('set(BRANDING_WINDOWS_ICON "$iconPath")')
    ..writeln('set(BRANDING_LINUX_ICON "./branding/app_icon.png")');
  file.writeAsStringSync(buffer.toString());
}

String _cmakeEscape(String value) => value
    .replaceAll('\\', '\\\\')
    .replaceAll('"', '\\"')
    .replaceAll(r'$', r'\$');

String _cEscape(String value) => value
    .replaceAll('\\', '\\\\')
    .replaceAll('"', '\\"')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r');

Uint8List _encodeIco(List<({int size, Uint8List png})> images) {
  final headerSize = 6 + 16 * images.length;
  var offset = headerSize;
  final entries = BytesBuilder();
  final data = BytesBuilder();
  for (final image in images) {
    final entry = ByteData(16)
      ..setUint8(0, image.size >= 256 ? 0 : image.size)
      ..setUint8(1, image.size >= 256 ? 0 : image.size)
      ..setUint8(2, 0)
      ..setUint8(3, 0)
      ..setUint16(4, 1, Endian.little)
      ..setUint16(6, 32, Endian.little)
      ..setUint32(8, image.png.length, Endian.little)
      ..setUint32(12, offset, Endian.little);
    entries.add(entry.buffer.asUint8List());
    data.add(image.png);
    offset += image.png.length;
  }
  final header = ByteData(6)
    ..setUint16(0, 0, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, images.length, Endian.little);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(entries.takeBytes())
        ..add(data.takeBytes()))
      .takeBytes();
}

void _writePackaging(BrandingConfig branding) {
  final root = branding.rootDir;
  final outputRoot = p.join(branding.outputDir, 'packaging');
  final replacements = <String, String>{
    'display_name': branding.name,
    'package_name': branding.name,
    'generic_name': branding.name,
    'app_name': branding.name,
    'executable_name': '${branding.binaryName}.exe',
    'output_base_file_name': '${branding.binaryName}.exe',
    'publisher_url': branding.websiteUrl,
    'setup_icon_file': 'build/branding/windows/app_icon.ico',
    'startup_wm_class': branding.applicationId,
  };
  final templates = <String, String>{
    'linux/packaging/deb/make_config.yaml': 'linux/deb/make_config.yaml',
    'linux/packaging/rpm/make_config.yaml': 'linux/rpm/make_config.yaml',
    'linux/packaging/appimage/make_config.yaml':
        'linux/appimage/make_config.yaml',
    'windows/packaging/exe/make_config.yaml': 'windows/exe/make_config.yaml',
  };
  for (final entry in templates.entries) {
    final source = File(p.join(root, entry.key));
    if (!source.existsSync()) continue;
    var text = source.readAsStringSync();
    for (final replacement in replacements.entries) {
      final pattern = RegExp(
        '^${RegExp.escape(replacement.key)}:.*\$',
        multiLine: true,
      );
      text = text.replaceAllMapped(
        pattern,
        (_) => '${replacement.key}: ${_yamlScalar(replacement.value)}',
      );
    }
    text = text.replaceAllMapped(
      RegExp(r'^(\s*-\s*)GVBoard\s*$', multiLine: true),
      (match) => '${match.group(1)}${_yamlScalar(branding.name)}',
    );
    File(p.join(outputRoot, entry.value))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }
}

String _yamlScalar(String value) {
  if (RegExp(r'^[A-Za-z0-9 _./-]+$').hasMatch(value) &&
      !value.startsWith('-')) {
    return value;
  }
  return jsonEncode(value);
}

void _writePng(String path, RasterImage image) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(encodePng(image));
}
