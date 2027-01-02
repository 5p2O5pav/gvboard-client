import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:meta/meta.dart';

import '../common/auth_activity.dart';
import '../common/branding.dart';
import '../common/request.dart' show createVerifiedDio;
import '../oss/oss.dart';
import 'subscription.dart';
import 'user_center.dart';

class GvboardApiException implements Exception {
  const GvboardApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class GvboardAuthResult {
  const GvboardAuthResult({required this.token, required this.isAdmin});

  final String token;
  final bool isAdmin;

  factory GvboardAuthResult.fromJson(Map<String, dynamic> json) {
    return GvboardAuthResult(
      token: json['token'] as String? ?? '',
      isAdmin: json['is_admin'] as bool? ?? false,
    );
  }
}

class GvboardApi {
  GvboardApi(this.config, {Dio? dio}) : _dio = dio ?? createVerifiedDio();

  final OssConfig config;
  final Dio _dio;

  /// 生产路径默认使用强制证书校验的客户端（见 [createVerifiedDio]），
  /// 测试可注入自定义 Dio，因此此 getter 仅用于测试断言接线。
  @visibleForTesting
  Dio get dio => _dio;
  String? token;
  int _apiIndex = 0;

  OssApiEndpoint get _endpoint => config.apis[_apiIndex];

  String get currentApiId => _endpoint.id;

  Future<
    ({
      List<String> suffixes,
      bool emailCode,
      bool inviteRequired,
      bool closed,
      String captchaKey,
    })
  >
  registrationOptions({AuthActivityCallback? onActivity}) async {
    Map<String, dynamic> site;
    try {
      site = await _request<Map<String, dynamic>>(
        '/site',
        method: 'GET',
        authenticated: false,
        phase: AuthActivityPhase.site,
        onActivity: onActivity,
      );
    } on GvboardApiException {
      if (config.officialWebsite.isEmpty) rethrow;
      final website = config.officialWebsite;
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.site,
          type: AuthActivityType.siteWebsiteAttempt,
          endpoint: _hostOf(website),
        ),
      );
      try {
        final response = await _dio
            .get<String>(
              website,
              options: Options(responseType: ResponseType.plain),
            )
            .timeout(Duration(seconds: config.network.apiTimeoutSeconds));
        final match = RegExp(
          r'<script>window\.APP_CONFIG\s*=\s*(.*?)\s*;\s*</script>',
          dotAll: true,
        ).firstMatch(response.data ?? '');
        if (match == null) {
          onActivity?.call(
            const AuthActivity(
              phase: AuthActivityPhase.site,
              type: AuthActivityType.siteWebsiteMissing,
            ),
          );
          throw const FormatException('未获取到站点注册设置');
        }
        try {
          site = (jsonDecode(match.group(1)!) as Map).cast<String, dynamic>();
        } on Object catch (error) {
          onActivity?.call(
            AuthActivity(
              phase: AuthActivityPhase.site,
              type: AuthActivityType.siteWebsiteInvalid,
              failure: _failureFrom(error),
            ),
          );
          rethrow;
        }
        onActivity?.call(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteSuccess,
          ),
        );
      } on FormatException {
        rethrow;
      } on Object catch (error) {
        onActivity?.call(
          AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteInvalid,
            failure: _failureFrom(error),
          ),
        );
        rethrow;
      }
    }
    final register = site['register'];
    if (register is! Map) throw const FormatException('站点注册设置格式错误');
    final suffixes = register['email_suffixes'];
    final captchaKey = register['captcha_key'];
    return (
      suffixes: [
        if (suffixes is List)
          for (final suffix in suffixes.whereType<String>())
            if (suffix.trim().replaceFirst(RegExp(r'^@'), '').isNotEmpty)
              suffix.trim().replaceFirst(RegExp(r'^@'), ''),
      ],
      emailCode: register['email_code'] == true,
      inviteRequired: register['invite_required'] == true,
      closed: register['closed'] == true,
      captchaKey: captchaKey is String ? captchaKey.trim() : '',
    );
  }

  void selectApi(String? id) {
    if (id == null) return;
    final index = config.apis.indexWhere((api) => api.id == id);
    if (index >= 0) _apiIndex = index;
  }

  Future<GvboardAuthResult> login(
    String email,
    String password, {
    bool failover = true,
    AuthActivityCallback? onActivity,
  }) async {
    final data = await _request<Map<String, dynamic>>(
      '/auth/login',
      data: {'email': email, 'password': password},
      authenticated: false,
      failover: failover,
      phase: AuthActivityPhase.login,
      onActivity: onActivity,
    );
    return GvboardAuthResult.fromJson(data);
  }

  Future<GvboardAuthResult> register({
    required String email,
    required String password,
    String inviteCode = '',
    String emailCode = '',
    AuthActivityCallback? onActivity,
  }) async {
    final data = await _request<Map<String, dynamic>>(
      '/auth/register',
      data: {
        'email': email,
        'password': password,
        if (inviteCode.isNotEmpty) 'invite_code': inviteCode,
        if (emailCode.isNotEmpty) 'email_code': emailCode,
      },
      authenticated: false,
      phase: AuthActivityPhase.register,
      onActivity: onActivity,
    );
    return GvboardAuthResult.fromJson(data);
  }

  Future<void> sendEmailCode(
    String email,
    String scene, {
    AuthActivityCallback? onActivity,
  }) async {
    await _request<Object?>(
      '/auth/email-code',
      data: {'email': email, 'scene': scene},
      authenticated: false,
      phase: AuthActivityPhase.emailCode,
      onActivity: onActivity,
    );
  }

  Future<void> resetPassword({
    required String email,
    required String password,
    required String code,
    AuthActivityCallback? onActivity,
  }) async {
    await _request<Object?>(
      '/auth/reset-password',
      data: {'email': email, 'password': password, 'email_code': code},
      authenticated: false,
      phase: AuthActivityPhase.reset,
      onActivity: onActivity,
    );
  }

  Future<GvboardUserInfo> userInfo() async {
    return GvboardUserInfo.fromJson(
      await _request<Map<String, dynamic>>('/user/info', method: 'GET'),
    );
  }

  Future<GvboardUserStat> userStat() async {
    return GvboardUserStat.fromJson(
      await _request<Map<String, dynamic>>('/user/stat', method: 'GET'),
    );
  }

  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    await _request<Object>(
      '/user/password',
      data: {'old_password': oldPassword, 'new_password': newPassword},
    );
  }

  Future<List<GvboardSession>> sessions() async {
    final data = await _request<List<dynamic>>('/user/sessions', method: 'GET');
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) GvboardSession.fromJson(item),
    ];
  }

  Future<void> removeSession(String id) async {
    await _request<Object>(
      '/user/sessions/${Uri.encodeComponent(id)}',
      method: 'DELETE',
    );
  }

  Future<List<GvboardSubscription>> subscriptions() async {
    final data = await _request<List<dynamic>>(
      '/user/subscriptions',
      method: 'GET',
    );
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) GvboardSubscription.fromJson(item),
    ];
  }

  Future<GvboardSubscription> subscription(int id) async {
    return GvboardSubscription.fromJson(
      await _request<Map<String, dynamic>>(
        '/user/subscriptions/$id',
        method: 'GET',
      ),
    );
  }

  Future<String> resetSubscriptionSecurity(int id) async {
    final result = await _request<Object>(
      '/user/subscriptions/$id/reset-security',
    );
    return result.toString();
  }

  Future<GvboardNotice> notice(int id) async {
    return GvboardNotice.fromJson(
      await _request<Map<String, dynamic>>('/user/notices/$id', method: 'GET'),
    );
  }

  Future<List<GvboardNotice>> notices({
    int pageSize = 100,
    int maxPages = 5,
  }) async {
    final result = <GvboardNotice>[];
    var current = 1;
    var total = 0;
    do {
      final data = await _request<Map<String, dynamic>>(
        '/user/notices',
        method: 'GET',
        data: {'current': current, 'page_size': pageSize.clamp(1, 100)},
      );
      final rawList = data['list'];
      final list = rawList is List ? rawList : const [];
      for (final item in list) {
        if (item is Map) {
          result.add(GvboardNotice.fromJson(item.cast<String, dynamic>()));
        }
      }
      total = (data['total'] as num?)?.toInt() ?? result.length;
      current++;
    } while (result.length < total && current <= maxPages);
    return result;
  }

  Future<Map<String, dynamic>?> plan(int id) async {
    try {
      return await _request<Map<String, dynamic>?>(
        '/user/plans/$id',
        method: 'GET',
      );
    } on GvboardApiException {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> plans() async {
    final data = await _request<List<dynamic>>('/user/plans', method: 'GET');
    return data.whereType<Map<String, dynamic>>().toList();
  }

  Future<Map<String, dynamic>> orderPreview(Map<String, dynamic> input) {
    return _request<Map<String, dynamic>>('/user/orders/preview', data: input);
  }

  Future<String> createOrder(Map<String, dynamic> input) async {
    final data = await _request<Object>('/user/orders', data: input);
    return data.toString();
  }

  Future<Map<String, dynamic>> order(String tradeNo) {
    return _request<Map<String, dynamic>>(
      '/user/orders/$tradeNo',
      method: 'GET',
    );
  }

  Future<int> orderStatus(String tradeNo) {
    return _request<int>('/user/orders/$tradeNo/status', method: 'GET');
  }

  Future<List<GvboardOrder>> orders() async {
    final data = await _request<List<dynamic>>('/user/orders', method: 'GET');
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) GvboardOrder.fromJson(item),
    ];
  }

  Future<List<Map<String, dynamic>>> paymentMethods() async {
    final data = await _request<List<dynamic>>(
      '/user/payment-methods',
      method: 'GET',
    );
    return data.whereType<Map<String, dynamic>>().toList();
  }

  Future<Map<String, dynamic>> checkout(String tradeNo, int method) {
    return _request<Map<String, dynamic>>(
      '/user/orders/$tradeNo/checkout',
      data: {'method': method},
    );
  }

  Future<void> cancelOrder(String tradeNo) async {
    await _request<Object>('/user/orders/$tradeNo/cancel');
  }

  Future<Map<String, dynamic>> checkCoupon({
    required String code,
    required int planId,
    required String period,
  }) {
    return _request<Map<String, dynamic>>(
      '/user/coupons/check',
      data: {'code': code, 'plan_id': planId, 'period': period},
    );
  }

  Future<GvboardInviteOverview> invite() async {
    return GvboardInviteOverview.fromJson(
      await _request<Map<String, dynamic>>('/user/invite', method: 'GET'),
    );
  }

  Future<List<GvboardCommissionEntry>> commissions({
    int current = 1,
    int pageSize = 20,
  }) async {
    final result = await _request<Map<String, dynamic>>(
      '/user/invite/commissions',
      method: 'GET',
      data: {'current': current, 'page_size': pageSize},
    );
    final data = result['data'];
    if (data is! List) return const [];
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) GvboardCommissionEntry.fromJson(item),
    ];
  }

  Future<Map<String, dynamic>> generateInviteCode() {
    return _request<Map<String, dynamic>>('/user/invite/codes');
  }

  Future<List<GvboardTicket>> tickets() async {
    final data = await _request<List<dynamic>>('/user/tickets', method: 'GET');
    return [
      for (final item in data)
        if (item is Map<String, dynamic>) GvboardTicket.fromJson(item),
    ];
  }

  /// 工单详情（含按时间正序的全部消息）。
  Future<GvboardTicket> ticket(int id) async {
    return GvboardTicket.fromJson(
      await _request<Map<String, dynamic>>('/user/tickets/$id', method: 'GET'),
    );
  }

  /// 新建工单。同一用户同时只能有一个未关闭工单，违规时服务端返回
  /// “There are other unresolved tickets”。
  Future<GvboardTicket> createTicket({
    required String subject,
    required int level,
    required String message,
    int? subscriptionId,
  }) async {
    return GvboardTicket.fromJson(
      await _request<Map<String, dynamic>>(
        '/user/tickets',
        data: {
          'subject': subject,
          'level': level,
          'message': message,
          'subscription_id': ?subscriptionId,
        },
      ),
    );
  }

  /// 回复工单：客服回复前不能连续发送（服务端限制）。
  Future<void> replyTicket(int id, {required String message}) async {
    await _request<Object>(
      '/user/tickets/$id/reply',
      data: {'message': message},
    );
  }

  /// 关闭工单。
  Future<void> closeTicket(int id) async {
    await _request<Object>('/user/tickets/$id/close');
  }

  /// 知识库列表：按分类分组，后端已排好序。
  Future<List<GvboardKnowledgeCategory>> knowledge() async {
    final data = await _request<List<dynamic>>(
      '/user/knowledge',
      method: 'GET',
    );
    return [
      for (final item in data)
        if (item is Map<String, dynamic>)
          GvboardKnowledgeCategory.fromJson(item),
    ];
  }

  /// 知识库文章详情（HTML 正文，服务端已替换站点/订阅变量）。
  Future<GvboardKnowledgeArticle> knowledgeArticle(int id) async {
    return GvboardKnowledgeArticle.fromJson(
      await _request<Map<String, dynamic>>(
        '/user/knowledge/$id',
        method: 'GET',
      ),
    );
  }

  Future<T> _request<T>(
    String path, {
    Map<String, dynamic>? data,
    String method = 'POST',
    bool authenticated = true,
    bool failover = true,
    AuthActivityPhase? phase,
    AuthActivityCallback? onActivity,
  }) async {
    if (config.apis.isEmpty) {
      throw const GvboardApiException('未配置 $appName API');
    }
    Object? lastError;
    final start = _apiIndex;
    final endpointCount = failover ? config.apis.length : 1;
    for (
      var endpointAttempt = 0;
      endpointAttempt < endpointCount;
      endpointAttempt++
    ) {
      final index = (start + endpointAttempt) % config.apis.length;
      final endpoint = config.apis[index];
      final retries = config.network.apiRetryCount.clamp(0, 5);
      for (var retry = 0; retry <= retries; retry++) {
        if (phase != null) {
          onActivity?.call(
            AuthActivity(
              phase: phase,
              type: _attemptType(phase),
              attempt: endpointAttempt + 1,
              total: endpointCount,
              endpoint: _hostOf(endpoint.baseUrl),
              apiId: endpoint.id,
            ),
          );
          if (!_isSitePhase(phase)) {
            onActivity?.call(
              AuthActivity(
                phase: phase,
                type: AuthActivityType.authVerifying,
                attempt: endpointAttempt + 1,
                total: endpointCount,
                endpoint: _hostOf(endpoint.baseUrl),
                apiId: endpoint.id,
              ),
            );
          }
        }
        Object? attemptError;
        try {
          final response = await _dio
              .request<Object?>(
                '${endpoint.baseUrl}$path',
                queryParameters: method == 'GET' ? data : null,
                data: method == 'GET' ? null : data,
                options: Options(
                  method: method,
                  responseType: ResponseType.json,
                  headers: {
                    if (authenticated && token != null && token!.isNotEmpty)
                      'Authorization': 'Bearer $token',
                  },
                  validateStatus: (status) => status != null,
                ),
              )
              .timeout(Duration(seconds: config.network.apiTimeoutSeconds));
          final statusCode = response.statusCode;
          final body = response.data;
          if (statusCode != null && statusCode >= 500) {
            final message = body is Map
                ? _errorMessage(
                    body.cast<String, dynamic>(),
                    statusCode,
                    fallback: '$appName 服务暂时不可用',
                  )
                : '$appName 服务暂时不可用';
            throw GvboardApiException(message, statusCode: statusCode);
          }
          if (body is! Map) {
            throw GvboardApiException(
              statusCode == null
                  ? '$appName 返回格式错误'
                  : '$appName 返回格式错误（HTTP $statusCode）',
              statusCode: statusCode,
            );
          }
          final envelope = body.cast<String, dynamic>();
          final envelopeCode = envelope['code'];
          final failedEnvelope = envelopeCode is num && envelopeCode != 0;
          if (statusCode == null || statusCode >= 400 || failedEnvelope) {
            final errorStatus = statusCode != null && statusCode >= 400
                ? statusCode
                : failedEnvelope
                ? envelopeCode.toInt()
                : statusCode;
            throw GvboardApiException(
              _errorMessage(envelope, errorStatus),
              statusCode: errorStatus,
            );
          }
          if (envelope['data'] is T) {
            // 成功时才把优选线路推进到本次成功的端点。尝试阶段不写
            // _apiIndex，避免并发请求互相覆盖对方的线路记录。
            _apiIndex = index;
            return envelope['data'] as T;
          }
          if (envelope['data'] == null) {
            // 可空 T 在上面的 `is T` 分支已经返回，走到这里说明 T 非空，
            // `null as T` 会抛出无法被 catch(Error) 捕获的 TypeError 并
            // 穿透重试/failover，因此按缺少 data 字段处理。
            throw const GvboardApiException('$appName 响应缺少 data 字段');
          }
          throw const GvboardApiException('$appName 响应缺少 data 字段');
        } on DioException catch (error) {
          attemptError = error;
        } on TimeoutException catch (error) {
          attemptError = error;
        } on GvboardApiException catch (error) {
          attemptError = error;
        } on Exception catch (error) {
          attemptError = error;
        }

        lastError = attemptError;
        final canFailover = _canFailover(attemptError);
        if (!canFailover) {
          if (phase != null) {
            onActivity?.call(
              AuthActivity(
                phase: phase,
                type: _terminalType(phase),
                attempt: endpointAttempt + 1,
                total: endpointCount,
                endpoint: _hostOf(endpoint.baseUrl),
                apiId: endpoint.id,
                failure: _failureFrom(attemptError),
              ),
            );
          }
          if (attemptError is GvboardApiException) throw attemptError;
          throw GvboardApiException(
            '无法连接 $appName：${_networkErrorMessage(attemptError)}',
          );
        }
        if (retry < retries && _canRetrySameEndpoint(attemptError)) {
          if (phase != null) {
            onActivity?.call(
              AuthActivity(
                phase: phase,
                type: _retrySameType(phase),
                attempt: endpointAttempt + 1,
                total: endpointCount,
                retry: retry + 1,
                retryTotal: retries,
                endpoint: _hostOf(endpoint.baseUrl),
                apiId: endpoint.id,
                failure: _failureFrom(attemptError),
              ),
            );
          }
          continue;
        }
        if (endpointAttempt + 1 < endpointCount) {
          if (phase != null) {
            onActivity?.call(
              AuthActivity(
                phase: phase,
                type: _retryNextType(phase),
                attempt: endpointAttempt + 1,
                total: endpointCount,
                endpoint: _hostOf(endpoint.baseUrl),
                apiId: endpoint.id,
                failure: _failureFrom(attemptError),
              ),
            );
          }
        } else if (phase != null) {
          onActivity?.call(
            AuthActivity(
              phase: phase,
              type: _terminalType(phase),
              attempt: endpointAttempt + 1,
              total: endpointCount,
              endpoint: _hostOf(endpoint.baseUrl),
              apiId: endpoint.id,
              failure: _failureFrom(attemptError),
            ),
          );
        }
        break;
      }
    }
    // 总失败时不再回写 _apiIndex：顺序场景下尝试阶段未写它，等价于
    // 原来的回滚到 start；并发场景下则不会覆盖其他请求的成功记录。
    if (lastError is GvboardApiException) {
      final error = lastError;
      throw GvboardApiException(
        '无法连接 $appName：${error.message}',
        statusCode: error.statusCode,
      );
    }
    throw GvboardApiException(
      '无法连接 $appName：${_networkErrorMessage(lastError)}',
    );
  }

  bool _isSitePhase(AuthActivityPhase phase) => phase == AuthActivityPhase.site;

  AuthActivityType _attemptType(AuthActivityPhase phase) => _isSitePhase(phase)
      ? AuthActivityType.siteAttempt
      : AuthActivityType.authAttempt;

  AuthActivityType _retrySameType(AuthActivityPhase phase) =>
      _isSitePhase(phase)
      ? AuthActivityType.siteFailureRetrySame
      : AuthActivityType.authFailureRetrySame;

  AuthActivityType _retryNextType(AuthActivityPhase phase) =>
      _isSitePhase(phase)
      ? AuthActivityType.siteFailureRetryNext
      : AuthActivityType.authFailureRetryNext;

  AuthActivityType _terminalType(AuthActivityPhase phase) => _isSitePhase(phase)
      ? AuthActivityType.siteFailureTerminal
      : AuthActivityType.authFailureTerminal;

  bool _canRetrySameEndpoint(Object? error) {
    if (error is DioException) {
      return error.type != DioExceptionType.cancel;
    }
    if (error is TimeoutException) return true;
    if (error is GvboardApiException) {
      final status = error.statusCode;
      return status == null || status == 408 || status >= 500;
    }
    return false;
  }

  bool _canFailover(Object? error) {
    if (error is DioException) {
      return error.type != DioExceptionType.cancel;
    }
    if (error is GvboardApiException) {
      final status = error.statusCode;
      if (status == null) return true;
      if (status >= 500 || status == 408) return true;
      if (status >= 400) {
        return status == 404 || status == 405;
      }
      // Envelope/format errors that came back with a 2xx status are also
      // endpoint-specific and may succeed on the next configured line.
      return true;
    }
    return error is TimeoutException;
  }

  String? _hostOf(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host;
    return host == null || host.isEmpty ? url : host;
  }

  AuthFailureInfo _failureFrom(Object? error) {
    if (error is GvboardApiException) {
      final status = error.statusCode;
      if (status != null) {
        return AuthFailureInfo(
          kind: status >= 500 ? AuthFailureKind.server : AuthFailureKind.http,
          statusCode: status,
          detail: error.message,
        );
      }
      return AuthFailureInfo(
        kind: AuthFailureKind.server,
        detail: error.message,
      );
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
    if (error is TimeoutException) {
      return const AuthFailureInfo(kind: AuthFailureKind.timeout);
    }
    return AuthFailureInfo(
      kind: AuthFailureKind.unknown,
      detail: error == null ? '网络异常' : '$error',
    );
  }

  String _networkErrorMessage(Object? error) {
    if (error is DioException) {
      return switch (error.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.transformTimeout => '连接超时',
        DioExceptionType.badCertificate => 'TLS 证书错误',
        DioExceptionType.connectionError => '网络连接失败',
        DioExceptionType.cancel => '请求已取消',
        DioExceptionType.badResponse =>
          error.response?.statusCode == null
              ? '服务器响应异常'
              : '服务器响应异常（HTTP ${error.response!.statusCode}）',
        DioExceptionType.unknown => '网络异常',
      };
    }
    if (error is TimeoutException) return '连接超时';
    return '网络异常';
  }

  String _errorMessage(
    Map<String, dynamic> body,
    int? statusCode, {
    String? fallback,
  }) {
    final error = body['error'];
    final candidates = <Object?>[
      body['msg'],
      if (error is Map) error['msg'],
      if (error is Map) error['message'],
      body['message'],
      error,
      body['detail'],
    ];
    for (final candidate in candidates) {
      if (candidate is String && candidate.trim().isNotEmpty) {
        return candidate.trim();
      }
    }
    final code =
        statusCode ??
        (body['code'] is num ? (body['code'] as num).toInt() : null);
    final base = fallback ?? '$appName 请求失败';
    return code == null ? base : '$base（HTTP $code）';
  }
}
