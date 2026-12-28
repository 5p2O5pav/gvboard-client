import 'dart:convert';

/// Compile-time client identity and default service endpoints.
///
/// `tool/build.dart` (and the packaging workflow) inject every value here from
/// `branding.yaml`. The fallbacks below keep tests and plain `flutter run`
/// builds compiling; service endpoints intentionally have no baked-in address
/// and are only populated by the branding build step.
const appName = String.fromEnvironment('CLIENT_NAME', defaultValue: 'GVBoard');

const appShortName = String.fromEnvironment(
  'CLIENT_SHORT_NAME',
  defaultValue: appName,
);

const appApplicationId = String.fromEnvironment(
  'CLIENT_APPLICATION_ID',
  defaultValue: 'com.follow.gvboard',
);

const defaultWebsiteUrl = String.fromEnvironment('CLIENT_WEBSITE_URL');

const defaultCustomerServiceUrl = String.fromEnvironment(
  'CLIENT_CUSTOMER_SERVICE_URL',
);

const _defaultOssUrlsEncoded = String.fromEnvironment('CLIENT_OSS_URLS');

const bundleFallbackOss = bool.fromEnvironment(
  'CLIENT_BUNDLE_FALLBACK_OSS',
  defaultValue: true,
);

/// Remote encrypted OSS URLs in their configured order.
///
/// `CLIENT_OSS_URLS` is emitted by the branding build as a Base64 JSON list.
List<String> get defaultOssUrls {
  if (_defaultOssUrlsEncoded.trim().isEmpty) return const [];
  try {
    final decoded = utf8.decode(base64Decode(_defaultOssUrlsEncoded));
    final value = jsonDecode(decoded);
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  } on Object {
    return const [];
  }
}

const _defaultFallbackApiUrlsEncoded = String.fromEnvironment(
  'CLIENT_FALLBACK_API_URLS',
);

/// Fallback API endpoints encoded as a Base64 JSON string array at build time.
List<String> get defaultFallbackApiUrls {
  if (_defaultFallbackApiUrlsEncoded.trim().isEmpty) return const [];
  try {
    final decoded = utf8.decode(base64Decode(_defaultFallbackApiUrlsEncoded));
    final value = jsonDecode(decoded);
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  } on Object {
    return const [];
  }
}
