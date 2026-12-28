import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/common/branding.dart';
import 'package:gvboard/oss/oss.dart';

void main() {
  test('bundled fallback OSS config is built from branding values', () {
    final config = buildFallbackOssConfig(
      applicationId: 'com.example.client',
      name: 'My Client',
      shortName: 'MyC',
      websiteUrl: 'https://example.com',
      customerServiceUrl: 'https://example.com/support',
      apiUrls: const ['https://api.example.com', 'https://backup.example.com'],
    );

    expect(config.ossId, 'com.example.client.fallback');
    expect(config.brand.name, 'My Client');
    expect(config.brand.shortName, 'MyC');
    expect(config.websiteUrl, 'https://example.com');
    expect(config.customerService.url, 'https://example.com/support');
    expect(config.apis.map((api) => api.id), ['fallback_1', 'fallback_2']);
    expect(config.apis.map((api) => api.baseUrl), [
      'https://api.example.com',
      'https://backup.example.com',
    ]);
    expect(config.offline.maxDays, 7);
    config.validate(requireApi: true);
  });

  test('runtime branding defaults are only injected by the build wrapper', () {
    expect(defaultOssUrls, isEmpty);
    expect(defaultFallbackApiUrls, isEmpty);
    expect(buildBundledFallbackOssConfig(), isNull);
  });
}
