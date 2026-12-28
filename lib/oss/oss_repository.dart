import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:gvboard/common/auth_activity.dart';
import 'package:gvboard/common/constant.dart';
import 'package:gvboard/common/request.dart' show createVerifiedDio;
import 'package:meta/meta.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'oss_config.dart';

class OssConfigException implements Exception {
  const OssConfigException(this.kind, this.message);

  final AuthFailureKind kind;
  final String message;

  @override
  String toString() => message;
}

typedef OssRemoteLoader = Future<OssConfig> Function(String url);

class OssRepository {
  OssRepository({
    Dio? dio,
    List<String>? remoteUrls,
    OssRemoteLoader? remoteLoader,
  }) : _dio = dio ?? createVerifiedDio(),
       _remoteUrls = remoteUrls ?? defaultOssUrls,
       _remoteLoader = remoteLoader;

  final Dio _dio;

  /// 生产路径默认使用强制证书校验的客户端（见 [createVerifiedDio]），
  /// 测试可注入自定义 Dio，因此此 getter 仅用于测试断言接线。
  @visibleForTesting
  Dio get dio => _dio;
  final List<String> _remoteUrls;
  final OssRemoteLoader? _remoteLoader;

  Future<OssConfig> loadBundled({AuthActivityCallback? onActivity}) async {
    final configs = await loadBundledAll(onActivity: onActivity);
    if (configs.isEmpty) throw const FormatException('没有可用的 OSS 配置');
    return configs.first;
  }

  Future<List<OssConfig>> loadBundledAll({
    AuthActivityCallback? onActivity,
  }) async {
    void emit(AuthActivity activity) => onActivity?.call(activity);
    final configs = await _loadRemoteConfigs(onActivity: onActivity);
    if (configs.isNotEmpty) {
      final fallback = bundleFallbackOss
          ? buildBundledFallbackOssConfig()
          : null;
      if (fallback != null) configs.add(fallback);
      return configs;
    }
    emit(
      const AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossSearchingLocal,
      ),
    );
    emit(
      const AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossCheckingBundled,
      ),
    );
    final fallback = bundleFallbackOss ? buildBundledFallbackOssConfig() : null;
    if (fallback != null) {
      configs.add(fallback);
      emit(
        AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossBundledFound,
          endpoint: fallback.ossId,
        ),
      );
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossLocalFound,
        ),
      );
    } else {
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossBundledMissing,
        ),
      );
    }
    return configs;
  }

  Future<List<OssConfig>> _loadRemoteConfigs({
    AuthActivityCallback? onActivity,
  }) async {
    void emit(AuthActivity activity) => onActivity?.call(activity);
    final configs = <OssConfig>[];
    final urls = _remoteUrls;
    if (urls.isEmpty) {
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossRemoteFailed,
        ),
      );
      return configs;
    }
    for (var index = 0; index < urls.length; index++) {
      final attempt = index + 1;
      emit(
        AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossRemoteAttempt,
          attempt: attempt,
          total: urls.length,
          endpoint: _hostOf(urls[index]),
        ),
      );
      try {
        final config = await (_remoteLoader ?? loadRemoteEncrypted)(
          urls[index],
        );
        configs.add(config);
        emit(
          AuthActivity(
            phase: AuthActivityPhase.oss,
            type: AuthActivityType.ossRemoteSuccess,
            attempt: attempt,
            total: urls.length,
            endpoint: _hostOf(urls[index]),
          ),
        );
        return configs;
      } on Object catch (error) {
        final failure = _failureFrom(error);
        if (attempt < urls.length) {
          emit(
            AuthActivity(
              phase: AuthActivityPhase.oss,
              type: AuthActivityType.ossRemoteFailureRetryNext,
              attempt: attempt,
              total: urls.length,
              endpoint: _hostOf(urls[index]),
              failure: failure,
            ),
          );
        } else {
          emit(
            AuthActivity(
              phase: AuthActivityPhase.oss,
              type: AuthActivityType.ossRemoteFailed,
              attempt: attempt,
              total: urls.length,
              endpoint: _hostOf(urls[index]),
              failure: failure,
            ),
          );
        }
      }
    }
    return configs;
  }

  Future<OssConfig> loadRemoteEncrypted(String url) async {
    if (gvboardOssKey.isEmpty) {
      throw const OssConfigException(
        AuthFailureKind.format,
        '未配置 $appName OSS 解密密钥',
      );
    }
    final response = await _dio
        .get<String>(url, options: Options(responseType: ResponseType.plain))
        .timeout(const Duration(seconds: 8));
    final encoded = response.data;
    if (encoded == null || encoded.isEmpty) {
      throw const OssConfigException(AuthFailureKind.format, '加密 OSS 配置为空');
    }
    return decryptOssPayload(encoded, gvboardOssKey);
  }

  /// 与 `tool/encrypt_oss.dart` 的 AES-256-GCM 输出（nonce||cipher||tag 的
  /// Base64）互为逆操作。独立成方法，供加密工具的 round-trip 回归测试直接
  /// 调用；行为与原 `loadRemoteEncrypted` 内联实现完全一致。
  @visibleForTesting
  Future<OssConfig> decryptOssPayload(String encoded, String key) async {
    try {
      final encrypted = base64.decode(encoded.trim());
      if (encrypted.length <= 12 + 16) {
        throw const OssConfigException(AuthFailureKind.format, '加密 OSS 配置长度无效');
      }
      final secretKey = SecretKey(_deriveKey(key));
      final box = SecretBox.fromConcatenation(
        encrypted,
        nonceLength: 12,
        macLength: 16,
      );
      final clear = await AesGcm.with256bits().decrypt(
        box,
        secretKey: secretKey,
      );
      final config = OssConfig.fromText(utf8.decode(clear));
      config.validate(requireApi: true);
      return config;
    } on OssConfigException {
      rethrow;
    } on FormatException catch (error) {
      throw OssConfigException(AuthFailureKind.format, error.message);
    } on Object {
      throw const OssConfigException(AuthFailureKind.decrypt, 'OSS 配置解密失败');
    }
  }

  Future<List<OssConfig>> loadBundledOrCached({
    AuthActivityCallback? onActivity,
  }) async {
    void emit(AuthActivity activity) => onActivity?.call(activity);
    final cached = await loadCached(
      onActivity: onActivity,
      reportMissing: false,
    );
    if (cached.isNotEmpty) {
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossLocalFound,
        ),
      );
      return cached;
    }
    try {
      final configs = await loadBundledAll(onActivity: onActivity);
      if (configs.isNotEmpty) {
        await saveCached(configs);
        return configs;
      }
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossLocalMissing,
        ),
      );
      return await loadCached();
    } on Object {
      emit(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossLocalMissing,
        ),
      );
      return loadCached();
    }
  }

  /// Loads the last valid local configurations.
  ///
  /// Cached configurations remain usable until replaced by a valid refresh.
  Future<List<OssConfig>> loadCached({
    AuthActivityCallback? onActivity,
    bool reportMissing = true,
  }) async {
    onActivity?.call(
      const AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossLocalReading,
      ),
    );
    final preferences = await SharedPreferences.getInstance();
    final configs = await _readCached(preferences);
    if (configs.isNotEmpty) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossCacheFound,
          count: configs.length,
        ),
      );
    } else if (reportMissing) {
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossLocalMissing,
        ),
      );
    }
    return configs;
  }

  Future<void> saveCached(List<OssConfig> configs) => _saveCache(configs);

  Future<List<OssConfig>> refreshBundled({
    AuthActivityCallback? onActivity,
  }) async {
    // Refresh only tries remote sources. The packaged fallback must not replace
    // an already working cached remote configuration when a refresh fails.
    final configs = await _loadRemoteConfigs(onActivity: onActivity);
    if (configs.isEmpty) {
      throw const OssConfigException(AuthFailureKind.unknown, '没有可用的远程 OSS 配置');
    }
    final fallback = bundleFallbackOss ? buildBundledFallbackOssConfig() : null;
    if (fallback != null) configs.add(fallback);
    await saveCached(configs);
    return configs;
  }

  Future<OssConfig> loadRemote(String url, {Duration? timeout}) async {
    final response = await _dio
        .get<String>(url, options: Options(responseType: ResponseType.plain))
        .timeout(timeout ?? const Duration(seconds: 8));
    final body = response.data;
    if (body == null || body.isEmpty) {
      throw const FormatException('OSS 配置为空');
    }
    return OssConfig.fromText(body);
  }

  String encode(OssConfig config) {
    return jsonEncode({
      'schema_version': config.schemaVersion,
      'oss_id': config.ossId,
      'website_url': config.websiteUrl,
      'brand': {
        'name': config.brand.name,
        'short_name': config.brand.shortName,
        'logo_url': config.brand.logoUrl,
      },
      'apis': [
        for (final api in config.apis)
          {'id': api.id, 'base_url': api.baseUrl, 'priority': api.priority},
      ],
      'customer_service': {
        'type': config.customerService.type,
        'url': config.customerService.url,
      },
      'offline': {
        'enabled': config.offline.enabled,
        'max_days': config.offline.maxDays,
      },
      'client_update': {
        'latest_version': config.clientUpdate.latestVersion,
        'minimum_version': config.clientUpdate.minimumVersion,
        'update_url': config.clientUpdate.updateUrl,
        'release_notes': config.clientUpdate.releaseNotes,
      },
      'network': {
        'api_timeout_seconds': config.network.apiTimeoutSeconds,
        'api_retry_count': config.network.apiRetryCount,
      },
    });
  }

  Future<void> _saveCache(List<OssConfig> configs) async {
    final preferences = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    final kept = <String>{};
    for (final config in configs.where(
      (config) => config.apis.isNotEmpty && !config.isBundledFallback,
    )) {
      kept.add(config.ossId);
      await preferences.setString(
        'gvboard.oss.config.${config.ossId}',
        encode(config),
      );
      await preferences.setInt('gvboard.oss.cached_at.${config.ossId}', now);
    }
    // 远程配置列表是全集，缓存语义是“替换”：清除已下线的旧配置，
    // 避免它们在下次冷启动被复活并参与 failover。
    for (final key in preferences.getKeys().toList()) {
      if (!key.startsWith('gvboard.oss.config.')) continue;
      final ossId = key.substring('gvboard.oss.config.'.length);
      if (ossId.isEmpty || kept.contains(ossId)) continue;
      await preferences.remove(key);
      await preferences.remove('gvboard.oss.cached_at.$ossId');
    }
  }

  Future<List<OssConfig>> _readCached(SharedPreferences preferences) async {
    final configs = <({OssConfig config, int cachedAt})>[];
    for (final key in preferences.getKeys()) {
      if (!key.startsWith('gvboard.oss.config.')) continue;
      final raw = preferences.getString(key);
      if (raw == null) continue;
      try {
        final config = OssConfig.fromText(raw);
        config.validate(requireApi: true);
        if (config.isBundledFallback) continue;
        final cachedAt = preferences.getInt(
          'gvboard.oss.cached_at.${config.ossId}',
        );
        configs.add((config: config, cachedAt: cachedAt ?? 0));
      } on Object {
        continue;
      }
    }
    configs.sort((a, b) => b.cachedAt.compareTo(a.cachedAt));
    return [for (final entry in configs) entry.config];
  }

  String? _hostOf(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host;
    return host == null || host.isEmpty ? url : host;
  }

  AuthFailureInfo _failureFrom(Object error) {
    if (error is OssConfigException) {
      return AuthFailureInfo(kind: error.kind, detail: error.message);
    }
    if (error is TimeoutException) {
      return const AuthFailureInfo(kind: AuthFailureKind.timeout);
    }
    if (error is DioException) {
      final statusCode = error.response?.statusCode;
      return switch (error.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.transformTimeout => const AuthFailureInfo(
          kind: AuthFailureKind.timeout,
        ),
        DioExceptionType.badCertificate => const AuthFailureInfo(
          kind: AuthFailureKind.tls,
        ),
        DioExceptionType.connectionError => const AuthFailureInfo(
          kind: AuthFailureKind.connection,
          detail: '网络连接失败',
        ),
        DioExceptionType.badResponse => AuthFailureInfo(
          kind: AuthFailureKind.http,
          statusCode: statusCode,
          detail: statusCode == null ? '服务器响应异常' : 'HTTP $statusCode',
        ),
        DioExceptionType.cancel => const AuthFailureInfo(
          kind: AuthFailureKind.unknown,
          detail: '请求已取消',
        ),
        DioExceptionType.unknown =>
          error.error is SocketException
              ? const AuthFailureInfo(
                  kind: AuthFailureKind.connection,
                  detail: '网络连接失败',
                )
              : AuthFailureInfo(
                  kind: AuthFailureKind.unknown,
                  detail: error.message ?? '网络异常',
                ),
      };
    }
    if (error is FormatException) {
      return AuthFailureInfo(
        kind: AuthFailureKind.format,
        detail: error.message,
      );
    }
    if (error is SocketException) {
      return AuthFailureInfo(
        kind: AuthFailureKind.connection,
        detail: error.message,
      );
    }
    return AuthFailureInfo(kind: AuthFailureKind.unknown, detail: '$error');
  }

  List<int> _deriveKey(String raw) {
    final value = raw.trim();
    try {
      final decoded = base64.decode(value);
      if (decoded.length == 32) return decoded;
    } on FormatException {
      // Fall through to the hexadecimal form.
    }
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value)) {
      return Uint8List.fromList([
        for (var i = 0; i < value.length; i += 2)
          int.parse(value.substring(i, i + 2), radix: 16),
      ]);
    }
    throw const FormatException('$appName OSS 密钥必须是 32 字节 Base64 或 64 位十六进制');
  }
}

/// Bundled explicit-plaintext OSS configuration generated from the build-time
/// `branding.yaml` values. Used only when the remote OSS cannot be loaded and
/// `bundle_fallback_oss` is enabled in `build_config.yaml`.
OssConfig? buildBundledFallbackOssConfig() {
  final apiUrls = defaultFallbackApiUrls;
  if (apiUrls.isEmpty) return null;
  return buildFallbackOssConfig(
    applicationId: appApplicationId,
    name: appName,
    shortName: appShortName,
    websiteUrl: defaultWebsiteUrl,
    customerServiceUrl: defaultCustomerServiceUrl,
    apiUrls: apiUrls,
  );
}

OssConfig buildFallbackOssConfig({
  required String applicationId,
  required String name,
  required String shortName,
  required String websiteUrl,
  required String customerServiceUrl,
  required List<String> apiUrls,
}) {
  final config = OssConfig(
    schemaVersion: 1,
    ossId: '$applicationId.fallback',
    brand: OssBrand(name: name, shortName: shortName),
    apis: [
      for (final (index, url) in apiUrls.indexed)
        OssApiEndpoint(
          id: 'fallback_${index + 1}',
          baseUrl: url,
          priority: index + 1,
        ),
    ],
    customerService: OssCustomerService(type: 'web', url: customerServiceUrl),
    offline: const OssOfflinePolicy(enabled: true, maxDays: 7),
    clientUpdate: const OssClientUpdate(
      latestVersion: '',
      minimumVersion: '',
      updateUrl: '',
      releaseNotes: '',
    ),
    network: const OssNetworkPolicy(apiTimeoutSeconds: 10, apiRetryCount: 1),
    websiteUrl: websiteUrl,
  );
  config.validate(requireApi: true);
  return config;
}
