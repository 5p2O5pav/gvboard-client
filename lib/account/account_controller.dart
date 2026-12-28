import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../common/auth_activity.dart';
import '../common/branding.dart';
import '../gvboard/gvboard.dart';
import '../oss/oss.dart';
import 'account_state.dart';
import 'credential_store.dart';

class AccountController extends ValueNotifier<AccountState> {
  AccountController({
    CredentialStore? credentials,
    OssRepository? ossRepository,
    GvboardApi Function(OssConfig config)? apiFactory,
  }) : _credentials = credentials ?? CredentialStore(),
       _ossRepository = ossRepository ?? OssRepository(),
       _apiFactory = apiFactory ?? GvboardApi.new,
       super(const AccountState(status: AccountStatus.loading));

  final CredentialStore _credentials;
  final OssRepository _ossRepository;
  final GvboardApi Function(OssConfig config) _apiFactory;
  List<OssConfig> _configs = const [];
  GvboardApi? _api;
  bool _initialized = false;
  bool _disposed = false;
  bool _onlineAttemptActive = false;
  int _sessionEpoch = 0;
  Future<bool>? _reconnectFuture;
  Future<List<OssConfig>?>? _refreshingOssFuture;
  List<GvboardSubscription> _subscriptions = const [];
  Future<GvboardUserStat>? _dashboardStatFuture;
  String? _dashboardStatEmail;
  int? _selectedSubscriptionId;
  final Completer<void> _initialOnlineAttempt = Completer<void>();
  final AuthActivityLog authLog = AuthActivityLog();
  final Map<String, String> _preferredApiByOssId = {};
  final List<AuthActivityCallback> _refreshingOssListeners = [];

  AccountState get state => value;
  OssConfig? get oss => value.oss;
  GvboardApi? get api => _api;
  List<GvboardSubscription> get subscriptions => _subscriptions;
  int? get selectedSubscriptionId => _selectedSubscriptionId;

  String? preferredApiIdFor(String ossId) => _preferredApiByOssId[ossId];

  void recordPreferredApi(String ossId, String apiId) {
    if (ossId.isEmpty || apiId.isEmpty) return;
    _preferredApiByOssId[ossId] = apiId;
  }

  /// Finishes when the cold-start background restore has reached a final
  /// online/offline/expired/auth state, so startup work can decide whether an
  /// automatic update is possible.
  Future<void> get initialOnlineAttempt => _initialOnlineAttempt.future;

  Future<GvboardUserStat> dashboardStat() async {
    final credentials = await _credentials.read();
    final email = credentials?.email ?? '';
    if (_dashboardStatEmail != email) {
      _dashboardStatEmail = email;
      _dashboardStatFuture = _fetchDashboardStat(email);
    }
    return _dashboardStatFuture!;
  }

  Future<GvboardUserStat> _fetchDashboardStat(String email) async {
    final preferences = await SharedPreferences.getInstance();
    final key = 'gvboard.dashboard_stat.$email';
    final cached = preferences.getString(key);
    GvboardUserStat? cachedStat;
    if (cached != null) {
      try {
        cachedStat = GvboardUserStat.fromJson(
          (jsonDecode(cached) as Map).cast<String, dynamic>(),
        );
      } on Object {
        await preferences.remove(key);
      }
    }
    try {
      try {
        final stat = await requireApi().userStat();
        await preferences.setString(key, jsonEncode(stat.toJson()));
        return stat;
      } on Object {
        // 重置邮箱缓存，保证下次调用会重新发起请求，而不是对已置空的
        // _dashboardStatFuture 使用 `!` 断言抛出 TypeError。
        _dashboardStatFuture = null;
        _dashboardStatEmail = null;
        rethrow;
      }
    } on Object {
      if (cachedStat != null) return cachedStat;
      rethrow;
    }
  }

  GvboardSubscription? get selectedSubscription {
    final selected = _selectedSubscriptionId;
    for (final item in _subscriptions) {
      if (item.id == selected) return item;
    }
    for (final item in _subscriptions) {
      if (item.isPrimary) return item;
    }
    return _subscriptions.isEmpty ? null : _subscriptions.first;
  }

  Future<List<GvboardSubscription>> fetchSubscriptions() async {
    final api = _api;
    if (api == null || state.isOffline) {
      return _subscriptions;
    }
    try {
      final items = (await api.subscriptions())
          .where((item) => item.id > 0)
          .toList();
      await _saveSubscriptions(items);
      return items;
    } on Object {
      return _subscriptions;
    }
  }

  Future<GvboardSubscription?> fetchSubscription(int id) async {
    final api = requireApi();
    final item = await api.subscription(id);
    _subscriptions = [
      for (final current in _subscriptions)
        if (current.id != item.id) current,
      item,
    ];
    await _saveSubscriptions(_subscriptions);
    return item;
  }

  Future<void> selectSubscription(int id) async {
    if (!_subscriptions.any((item) => item.id == id)) return;
    _selectedSubscriptionId = id;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_selectedSubscriptionKey, id);
    notifyListeners();
  }

  Future<GvboardSubscription?> resetSubscriptionSecurity(int id) async {
    final url = await requireApi().resetSubscriptionSecurity(id);
    GvboardSubscription? existing;
    for (final item in _subscriptions) {
      if (item.id == id) {
        existing = item;
        break;
      }
    }
    if (existing == null) return null;
    final item = GvboardSubscription(
      id: existing.id,
      planId: existing.planId,
      planName: existing.planName,
      name: existing.name,
      isPrimary: existing.isPrimary,
      transferEnable: existing.transferEnable,
      upload: existing.upload,
      download: existing.download,
      deviceLimit: existing.deviceLimit,
      speedLimit: existing.speedLimit,
      expiredAt: existing.expiredAt,
      aliveIp: existing.aliveIp,
      subscribeUrl: url,
      banned: existing.banned,
      allowNewPeriod: existing.allowNewPeriod,
      resetDay: existing.resetDay,
    );
    _subscriptions = [
      for (final current in _subscriptions)
        if (current.id != item.id) current,
      item,
    ];
    await _saveSubscriptions(_subscriptions);
    notifyListeners();
    return item;
  }

  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    await requireApi().changePassword(
      oldPassword: oldPassword,
      newPassword: newPassword,
    );
    _sessionEpoch++;
    await _credentials.updatePassword(newPassword);
    _api = null;
    _setState(
      AccountState(
        status: AccountStatus.unauthenticated,
        oss: state.oss,
        hasOssCache: state.hasOssCache,
      ),
    );
  }

  /// Reuses the same restore pipeline as cold start. Concurrent calls share
  /// one in-flight attempt, so the retry button and the auto scheduler cannot
  /// overlap.
  Future<bool> reconnect({ReconnectTrigger trigger = ReconnectTrigger.manual}) {
    final inFlight = _reconnectFuture;
    if (inFlight != null) return inFlight;
    if (_disposed) return Future.value(false);
    if (state.status == AccountStatus.online) return Future.value(true);
    if (!state.isOffline || state.syncing || _onlineAttemptActive) {
      return Future.value(false);
    }
    final future = _doReconnect(trigger);
    _reconnectFuture = future;
    return future.whenComplete(() {
      if (identical(_reconnectFuture, future)) {
        _reconnectFuture = null;
      }
    });
  }

  Future<bool> _doReconnect(ReconnectTrigger trigger) async {
    final config = oss;
    if (config == null) return false;
    final epoch = _sessionEpoch;
    bool cancelled() => _disposed || epoch != _sessionEpoch;
    _setState(
      state.copyWith(
        reconnect: ReconnectAttempt(
          trigger: trigger,
          stage: ReconnectStage.checkingSession,
        ),
      ),
    );
    final credentials = await _credentials.read();
    if (cancelled()) return false;
    if (credentials == null) {
      _setState(
        state.copyWith(
          status: AccountStatus.offline,
          reconnect: null,
          syncing: false,
        ),
      );
      return false;
    }

    void onStage(ReconnectStage stage) {
      if (cancelled()) return;
      final current = value.reconnect;
      if (current == null || current.stage == stage) return;
      _setState(value.copyWith(reconnect: current.withStage(stage)));
    }

    if (credentials.token == null) {
      onStage(ReconnectStage.signingIn);
    }

    try {
      final initial = _configs.isNotEmpty
          ? List<OssConfig>.of(_configs)
          : <OssConfig>[config];
      var restored = await _attemptAllOss(
        initial,
        credentials,
        onStage: onStage,
        isCancelled: cancelled,
      );
      if (cancelled()) return false;
      if (restored) return true;
      onStage(ReconnectStage.refreshingOss);
      final refreshed = await _refreshOss();
      if (cancelled()) return false;
      if (refreshed != null) {
        restored = await _attemptAllOss(
          refreshed,
          credentials,
          onStage: onStage,
          isCancelled: cancelled,
        );
        if (cancelled()) return false;
      }
      if (restored) return true;
      _finishReconnectFailure(credentials);
      return false;
    } on Object {
      if (cancelled()) return false;
      _finishReconnectFailure(credentials);
      return false;
    }
  }

  void _finishReconnectFailure(
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials,
  ) {
    if (_disposed) return;
    final preferred = _configs.isEmpty
        ? state.oss
        : _preferredConfig(_configs, credentials.ossId);
    _setState(
      state.copyWith(
        status: AccountStatus.offline,
        oss: preferred,
        reconnect: null,
        syncing: false,
      ),
    );
  }

  GvboardApi requireApi() {
    final api = _api;
    if (api == null) throw const GvboardApiException('当前未连接 $appName');
    return api;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final credentials = await _credentials.read();
      // Restore local state first while refreshing OSS in the background.
      _configs = await _ossRepository.loadBundledOrCached(
        onActivity: authLog.add,
      );
      if (_configs.isEmpty) throw const FormatException('没有可用的 OSS 配置');
      final hasOssCache = (await _ossRepository.loadCached()).isNotEmpty;
      final config = _preferredConfig(_configs, credentials?.ossId);
      if (credentials == null) {
        _setState(
          AccountState(
            status: AccountStatus.unauthenticated,
            oss: config,
            hasOssCache: hasOssCache,
          ),
        );
        _completeInitialOnlineAttempt();
        unawaited(_refreshOss(onActivity: authLog.add));
        return;
      }
      await _loadSubscriptions(credentials.email);
      final cachedUser = await _loadCachedUser(credentials.email);
      final canStartOffline = _offlineAllowed(config, credentials.lastOnlineAt);
      _setState(
        AccountState(
          status: canStartOffline
              ? AccountStatus.offline
              : AccountStatus.loading,
          oss: config,
          user: cachedUser,
          error: canStartOffline ? '正在同步最新数据……' : null,
          syncing: canStartOffline,
          hasOssCache: hasOssCache,
          lastOnlineAt: credentials.lastOnlineAt,
        ),
      );
      _startBackgroundSync(_configs, credentials);
    } on Object catch (error) {
      _setState(
        AccountState(status: AccountStatus.unauthenticated, error: '$error'),
      );
      _completeInitialOnlineAttempt();
    }
  }

  void _completeInitialOnlineAttempt() {
    if (!_initialOnlineAttempt.isCompleted) {
      _initialOnlineAttempt.complete();
    }
  }

  OssConfig _preferredConfig(List<OssConfig> configs, String? ossId) {
    final nonFallback = [
      for (final config in configs)
        if (!config.isBundledFallback) config,
    ];
    final candidates = nonFallback.isEmpty ? configs : nonFallback;
    for (final config in candidates) {
      if (config.ossId == ossId) return config;
    }
    return candidates.first;
  }

  List<OssConfig> _orderConfigs(
    Iterable<OssConfig> configs, {
    String? preferredOssId,
  }) {
    final all = configs.toList();
    final ordered = [
      for (final config in all)
        if (!config.isBundledFallback) config,
      for (final config in all)
        if (config.isBundledFallback) config,
    ];
    if (preferredOssId != null) {
      final index = ordered.indexWhere(
        (config) => !config.isBundledFallback && config.ossId == preferredOssId,
      );
      if (index > 0) ordered.insert(0, ordered.removeAt(index));
    }
    return ordered;
  }

  bool _offlineAllowed(OssConfig config, int? lastOnlineAt) {
    return config.offline.enabled &&
        lastOnlineAt != null &&
        DateTime.now().difference(
              DateTime.fromMillisecondsSinceEpoch(lastOnlineAt),
            ) <=
            Duration(days: config.offline.maxDays);
  }

  void _startBackgroundSync(
    List<OssConfig> initialConfigs,
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials,
  ) {
    if (_onlineAttemptActive) return;
    _onlineAttemptActive = true;
    final epoch = _sessionEpoch;
    bool cancelled() => _disposed || epoch != _sessionEpoch;
    final refresh = _refreshOss(onActivity: authLog.add);
    Future<void>(() async {
      List<OssConfig>? refreshed;
      try {
        var restored = await _attemptAllOss(
          initialConfigs,
          credentials,
          isCancelled: cancelled,
        );
        if (cancelled()) return;
        if (!restored) {
          refreshed = await refresh;
          if (cancelled()) return;
          if (refreshed != null) {
            restored = await _attemptAllOss(
              refreshed,
              credentials,
              isCancelled: cancelled,
            );
            if (cancelled()) return;
          }
        } else {
          refreshed = await refresh;
          if (cancelled()) return;
        }
        if (!restored && state.status != AccountStatus.online) {
          _setRestoreFailure(
            _preferredConfig(_configs, credentials.ossId),
            credentials,
          );
        }
      } on Object {
        if (!cancelled() && state.status != AccountStatus.online) {
          _setRestoreFailure(
            _preferredConfig(_configs, credentials.ossId),
            credentials,
          );
        }
      } finally {
        _onlineAttemptActive = false;
        _completeInitialOnlineAttempt();
      }
    });
  }

  /// Re-runs the OSS refresh round without overlapping one already in flight.
  Future<void> refreshOss({AuthActivityCallback? onActivity}) async {
    await _refreshOss(onActivity: onActivity);
  }

  Future<List<OssConfig>?> _refreshOss({AuthActivityCallback? onActivity}) {
    if (onActivity != null) _refreshingOssListeners.add(onActivity);
    final inFlight = _refreshingOssFuture;
    if (inFlight != null) return inFlight;
    void emit(AuthActivity activity) {
      for (final listener in List<AuthActivityCallback>.of(
        _refreshingOssListeners,
      )) {
        listener(activity);
      }
    }

    late final Future<List<OssConfig>?> future;
    future = _doRefreshOss(emit).whenComplete(() {
      if (identical(_refreshingOssFuture, future)) {
        _refreshingOssFuture = null;
        _refreshingOssListeners.clear();
      }
    });
    _refreshingOssFuture = future;
    return future;
  }

  Future<List<OssConfig>?> _doRefreshOss(
    AuthActivityCallback onActivity,
  ) async {
    try {
      final configs = await _ossRepository.refreshBundled(
        onActivity: onActivity,
      );
      _configs = configs;
      final config = _preferredConfig(configs, state.oss?.ossId);
      if (state.oss != config || !state.hasOssCache) {
        _setState(state.copyWith(oss: config, hasOssCache: true));
      }
      return configs;
    } on Object catch (error) {
      onActivity(
        AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossRefreshFailed,
          failure: _failureFromError(error),
        ),
      );
      return null;
    }
  }

  void _setRestoreFailure(
    OssConfig config,
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials,
  ) {
    final lastOnlineAt = credentials.lastOnlineAt;
    final offlineAllowed =
        config.offline.enabled &&
        lastOnlineAt != null &&
        DateTime.now().difference(
              DateTime.fromMillisecondsSinceEpoch(lastOnlineAt),
            ) <=
            Duration(days: config.offline.maxDays);
    _setState(
      AccountState(
        status: offlineAllowed ? AccountStatus.offline : AccountStatus.expired,
        oss: config,
        user: state.user,
        error: offlineAllowed
            ? '当前无法连接服务器，已进入离线模式。当前显示的是上次缓存的节点数据'
            : '登录状态已过期，请连接网络后重新登录',
        hasOssCache: state.hasOssCache,
        lastOnlineAt: credentials.lastOnlineAt,
      ),
    );
  }

  static const _subscriptionsKey = 'gvboard.subscriptions';
  static const _selectedSubscriptionKey = 'gvboard.selected_subscription_id';

  Future<void> _loadSubscriptions(String email) async {
    final preferences = await SharedPreferences.getInstance();
    final owner = preferences.getString('$_subscriptionsKey.owner');
    if (owner != email) {
      _subscriptions = const [];
      _selectedSubscriptionId = null;
      return;
    }
    final raw = preferences.getString(_subscriptionsKey);
    if (raw == null) return;
    try {
      final json = jsonDecode(raw);
      if (json is List) {
        _subscriptions = [
          for (final item in json)
            if (item is Map) GvboardSubscription.fromJson(item.cast()),
        ];
      }
      _selectedSubscriptionId = preferences.getInt(_selectedSubscriptionKey);
    } on Object {
      _subscriptions = const [];
    }
  }

  Future<GvboardUserInfo?> _loadCachedUser(String email) async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString('gvboard.user.$email');
    if (raw == null) return null;
    try {
      final json = (jsonDecode(raw) as Map).cast<String, dynamic>();
      return GvboardUserInfo.fromJson(json);
    } on Object {
      await preferences.remove('gvboard.user.$email');
      return null;
    }
  }

  Future<void> _saveCachedUser(GvboardUserInfo user) async {
    final email = (await _credentials.read())?.email;
    if (email == null) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      'gvboard.user.$email',
      jsonEncode({
        'id': user.id,
        'email': user.email,
        'balance': user.balance,
        'commission_balance': user.commissionBalance,
        'subscription_limit': user.subscriptionLimit,
        'created_at': user.createdAt,
      }),
    );
  }

  Future<void> _saveSubscriptions(List<GvboardSubscription> items) async {
    _subscriptions = items;
    final email = (await _credentials.read())?.email;
    if (email == null) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _subscriptionsKey,
      jsonEncode([for (final item in items) item.toJson()]),
    );
    await preferences.setString('$_subscriptionsKey.owner', email);
    if (_selectedSubscriptionId != null &&
        !items.any((item) => item.id == _selectedSubscriptionId)) {
      _selectedSubscriptionId = null;
      await preferences.remove(_selectedSubscriptionKey);
    }
    notifyListeners();
  }

  Future<bool> _attemptAllOss(
    List<OssConfig> configs,
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials, {
    void Function(ReconnectStage stage)? onStage,
    bool Function()? isCancelled,
  }) async {
    final ordered = _orderConfigs(configs, preferredOssId: credentials.ossId);
    for (final config in ordered) {
      if (isCancelled?.call() ?? false) return false;
      try {
        if (await _restoreOnline(
          config,
          credentials,
          onStage: onStage,
          isCancelled: isCancelled,
        )) {
          return true;
        }
      } on Object {
        continue;
      }
    }
    return false;
  }

  Future<bool> _restoreOnline(
    OssConfig config,
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials, {
    void Function(ReconnectStage stage)? onStage,
    bool Function()? isCancelled,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    final api = _createApi(config)..selectApi(credentials.apiId);
    if (credentials.token != null) {
      api.token = credentials.token;
      onStage?.call(ReconnectStage.checkingSession);
      try {
        final user = await api.userInfo().timeout(const Duration(seconds: 10));
        if (cancelled()) return false;
        return await _finishRestore(
          api,
          config,
          user,
          credentials,
          isCancelled: isCancelled,
        );
      } on GvboardApiException catch (error) {
        if (_isAuthenticationError(error)) {
          api.token = null;
        } else {
          onStage?.call(ReconnectStage.switchingApi);
        }
      } on Object {
        onStage?.call(ReconnectStage.switchingApi);
      }
    }
    if (cancelled()) return false;
    onStage?.call(ReconnectStage.signingIn);
    final result = await api
        .login(credentials.email, credentials.password)
        .timeout(const Duration(seconds: 10));
    if (cancelled()) return false;
    api.token = result.token;
    recordPreferredApi(config.ossId, api.currentApiId);
    onStage?.call(ReconnectStage.loadingUser);
    final user = await api.userInfo().timeout(const Duration(seconds: 10));
    if (cancelled()) return false;
    return _finishRestore(
      api,
      config,
      user,
      credentials,
      isCancelled: isCancelled,
    );
  }

  Future<void> login(
    String email,
    String password, {
    AuthActivityCallback? onActivity,
  }) async {
    final config = oss;
    if (config == null) return;
    _sessionEpoch++;
    _setState(AccountState(status: AccountStatus.authenticating, oss: config));
    Object? lastError;
    final candidates = _orderConfigs(
      _configs.isEmpty ? [config] : _configs,
      preferredOssId: config.ossId,
    );
    for (final candidate in candidates) {
      try {
        final api = _createApi(candidate);
        final result = await api.login(
          email.trim(),
          password,
          onActivity: onActivity,
        );
        if (result.token.isEmpty) {
          throw const GvboardApiException('登录响应缺少 Token');
        }
        api.token = result.token;
        recordPreferredApi(candidate.ossId, api.currentApiId);
        onActivity?.call(
          const AuthActivity(
            phase: AuthActivityPhase.login,
            type: AuthActivityType.authLoadingUser,
          ),
        );
        final user = await api.userInfo();
        onActivity?.call(
          const AuthActivity(
            phase: AuthActivityPhase.login,
            type: AuthActivityType.authSaving,
          ),
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        await _credentials.save(
          email: email.trim(),
          password: password,
          token: result.token,
          ossId: candidate.ossId,
          apiId: api.currentApiId,
          lastOnlineAt: now,
        );
        await _saveCachedUser(user);
        _setState(
          AccountState(
            status: AccountStatus.online,
            oss: candidate,
            user: user,
            hasOssCache: state.hasOssCache,
            lastOnlineAt: now,
          ),
        );
        onActivity?.call(
          const AuthActivity(
            phase: AuthActivityPhase.login,
            type: AuthActivityType.authSuccess,
          ),
        );
        return;
      } on GvboardApiException catch (error) {
        lastError = error;
        if (_isAuthenticationError(error)) break;
      } on Object catch (error) {
        lastError = error;
      }
    }
    if (lastError != null) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.login,
          type: AuthActivityType.authFailed,
          failure: _failureFromError(lastError),
        ),
      );
      _setState(
        AccountState(
          status: AccountStatus.unauthenticated,
          oss: config,
          error: '$lastError',
        ),
      );
      if (lastError is Exception) {
        throw lastError;
      }
      throw Exception('$lastError');
    }
  }

  Future<void> register(
    String email,
    String password, {
    String inviteCode = '',
    String emailCode = '',
    AuthActivityCallback? onActivity,
  }) async {
    final config = oss;
    if (config == null) return;
    _sessionEpoch++;
    try {
      final api = _createApi(config);
      final result = await api.register(
        email: email.trim(),
        password: password,
        inviteCode: inviteCode.trim(),
        emailCode: emailCode.trim(),
        onActivity: onActivity,
      );
      if (result.token.isEmpty) throw const GvboardApiException('注册响应缺少 Token');
      api.token = result.token;
      recordPreferredApi(config.ossId, api.currentApiId);
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.register,
          type: AuthActivityType.authLoadingUser,
        ),
      );
      final user = await api.userInfo();
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.register,
          type: AuthActivityType.authSaving,
        ),
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await _credentials.save(
        email: email.trim(),
        password: password,
        token: result.token,
        ossId: config.ossId,
        apiId: api.currentApiId,
        lastOnlineAt: now,
      );
      await _saveCachedUser(user);
      _setState(
        AccountState(
          status: AccountStatus.online,
          oss: config,
          user: user,
          hasOssCache: state.hasOssCache,
          lastOnlineAt: now,
        ),
      );
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.register,
          type: AuthActivityType.authSuccess,
        ),
      );
    } on Object catch (error) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.register,
          type: AuthActivityType.authFailed,
          failure: _failureFromError(error),
        ),
      );
      rethrow;
    }
  }

  Future<void> sendEmailCode(
    String email,
    String scene, {
    AuthActivityCallback? onActivity,
  }) async {
    final config = oss;
    if (config == null) return;
    try {
      final api = _createApi(config);
      await api.sendEmailCode(email.trim(), scene, onActivity: onActivity);
      recordPreferredApi(config.ossId, api.currentApiId);
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.emailCode,
          type: AuthActivityType.authSuccess,
        ),
      );
    } on Object catch (error) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.emailCode,
          type: AuthActivityType.authFailed,
          failure: _failureFromError(error),
        ),
      );
      rethrow;
    }
  }

  Future<void> resetPassword({
    required String email,
    required String password,
    required String code,
    AuthActivityCallback? onActivity,
  }) async {
    final config = oss;
    if (config == null) return;
    try {
      final api = _createApi(config);
      await api.resetPassword(
        email: email.trim(),
        password: password,
        code: code.trim(),
        onActivity: onActivity,
      );
      recordPreferredApi(config.ossId, api.currentApiId);
      onActivity?.call(
        const AuthActivity(
          phase: AuthActivityPhase.reset,
          type: AuthActivityType.authSuccess,
        ),
      );
    } on Object catch (error) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.reset,
          type: AuthActivityType.authFailed,
          failure: _failureFromError(error),
        ),
      );
      rethrow;
    }
  }

  Future<bool> _finishRestore(
    GvboardApi api,
    OssConfig config,
    GvboardUserInfo user,
    ({
      String email,
      String password,
      String? token,
      String? ossId,
      String? apiId,
      int? lastOnlineAt,
    })
    credentials, {
    bool Function()? isCancelled,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    if (cancelled()) return false;
    recordPreferredApi(config.ossId, api.currentApiId);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _credentials.save(
      email: credentials.email,
      password: credentials.password,
      token: api.token ?? '',
      ossId: config.ossId,
      apiId: api.currentApiId,
      lastOnlineAt: now,
    );
    if (cancelled()) return false;
    await _saveCachedUser(user);
    if (cancelled()) return false;
    _setState(
      AccountState(
        status: AccountStatus.online,
        oss: config,
        user: user,
        hasOssCache: state.hasOssCache,
        lastOnlineAt: now,
      ),
    );
    return true;
  }

  GvboardApi _createApi(OssConfig config) {
    final api = _apiFactory(config);
    final preferred = _preferredApiByOssId[config.ossId];
    if (preferred != null) api.selectApi(preferred);
    _api = api;
    return api;
  }

  /// Ends the signed-in session without touching cached OSS configuration or
  /// cached profile/subscription data.
  Future<void> logout() async {
    _sessionEpoch++;
    authLog.clear();
    // 尽力通知服务器吊销当前会话：发一次请求但不等待结果，任何失败都
    // 不影响本地退出清理；会话本身由服务器自身的过期策略兜底。
    final api = _api;
    if (api != null && api.token?.isNotEmpty == true) {
      unawaited(_revokeCurrentSession(api));
    }
    await _credentials.clear();
    _api = null;
    _setState(
      AccountState(
        status: AccountStatus.unauthenticated,
        oss: oss,
        hasOssCache: state.hasOssCache,
      ),
    );
  }

  Future<void> _revokeCurrentSession(GvboardApi api) async {
    try {
      final sessions = await api.sessions();
      for (final session in sessions) {
        if (session.current && session.id.isNotEmpty) {
          await api.removeSession(session.id);
          break;
        }
      }
    } on Object {
      // 通知失败即放弃：本地退出不因此改变。
    }
  }

  void clearError() {
    if (value.error == null) return;
    value = value.copyWith(error: null);
  }

  void _setState(AccountState state) {
    if (_disposed) return;
    value = state;
  }

  @override
  void dispose() {
    _disposed = true;
    authLog.dispose();
    super.dispose();
  }

  bool _isAuthenticationError(GvboardApiException error) {
    final statusCode = error.statusCode;
    return statusCode != null &&
        statusCode >= 400 &&
        statusCode < 500 &&
        statusCode != 404 &&
        statusCode != 405 &&
        statusCode != 408;
  }

  AuthFailureInfo _failureFromError(Object? error) {
    if (error is GvboardApiException) {
      final status = error.statusCode;
      return AuthFailureInfo(
        kind: status == null
            ? AuthFailureKind.server
            : status >= 500
            ? AuthFailureKind.server
            : AuthFailureKind.http,
        statusCode: status,
        detail: error.message,
      );
    }
    if (error is OssConfigException) {
      return AuthFailureInfo(kind: error.kind, detail: error.message);
    }
    if (error is FormatException) {
      return AuthFailureInfo(
        kind: AuthFailureKind.format,
        detail: error.message,
      );
    }
    return AuthFailureInfo(
      kind: AuthFailureKind.unknown,
      detail: error == null ? '网络异常' : '$error',
    );
  }
}
