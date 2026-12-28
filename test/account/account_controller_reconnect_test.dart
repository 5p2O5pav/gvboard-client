import 'dart:async';

import 'package:gvboard/account/account.dart';
import 'package:gvboard/common/auth_activity.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Stored = ({
  String email,
  String password,
  String? token,
  String? ossId,
  String? apiId,
  int? lastOnlineAt,
});

class _MemoryCredentials extends CredentialStore {
  _MemoryCredentials(this.stored);

  _Stored? stored;
  int saves = 0;

  @override
  Future<_Stored?> read() async => stored;

  @override
  Future<void> save({
    required String email,
    required String password,
    required String token,
    required String ossId,
    String? apiId,
    required int lastOnlineAt,
  }) async {
    saves++;
    stored = (
      email: email,
      password: password,
      token: token,
      ossId: ossId,
      apiId: apiId,
      lastOnlineAt: lastOnlineAt,
    );
  }

  @override
  Future<void> clear() async {
    stored = null;
  }
}

class _FakeOssRepository extends OssRepository {
  _FakeOssRepository([this.configs]);

  final List<OssConfig>? configs;

  @override
  Future<List<OssConfig>> refreshBundled({
    AuthActivityCallback? onActivity,
  }) async {
    final items = configs;
    if (items == null) throw const FormatException('offline');
    return items;
  }
}

class _FakeApi extends GvboardApi {
  _FakeApi(super.config);

  final userInfoResults = <Object>[];
  final loginResults = <Object>[];
  int loginCalls = 0;
  Completer<void>? userInfoGate;
  Completer<void>? userInfoStarted;

  @override
  Future<GvboardUserInfo> userInfo() async {
    final started = userInfoStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = userInfoGate;
    if (gate != null) await gate.future;
    final next = userInfoResults.removeAt(0);
    if (next is Exception) throw next;
    return next as GvboardUserInfo;
  }

  @override
  Future<GvboardAuthResult> login(
    String email,
    String password, {
    bool failover = true,
    AuthActivityCallback? onActivity,
  }) async {
    loginCalls++;
    if (loginResults.isEmpty) {
      throw const GvboardApiException('offline');
    }
    final next = loginResults.removeAt(0);
    if (next is Exception) throw next;
    return next as GvboardAuthResult;
  }
}

OssConfig _config() => OssConfig.fromJson({
  'schema_version': 1,
  'oss_id': 'test',
  'brand': {'name': 'GVBoard'},
  'apis': [
    {'id': 'main', 'base_url': 'https://api.example.com'},
  ],
  'offline': {'enabled': true, 'max_days': 7},
});

const _user = GvboardUserInfo(
  id: 1,
  email: 'user@example.com',
  balance: 0,
  commissionBalance: 0,
  subscriptionLimit: 1,
  createdAt: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ({
    AccountController controller,
    _MemoryCredentials credentials,
    _FakeApi api,
    List<ReconnectStage> stages,
  })
  create({String? token = 'token', int? lastOnlineAt}) {
    final config = _config();
    final credentials = _MemoryCredentials((
      email: 'user@example.com',
      password: 'password',
      token: token,
      ossId: 'test',
      apiId: 'main',
      lastOnlineAt: lastOnlineAt ?? DateTime.now().millisecondsSinceEpoch,
    ));
    final api = _FakeApi(config);
    final controller = AccountController(
      credentials: credentials,
      ossRepository: _FakeOssRepository(),
      apiFactory: (_) => api,
    );
    addTearDown(controller.dispose);
    controller.value = AccountState(
      status: AccountStatus.offline,
      oss: config,
      user: _user,
      error: '当前无法连接服务器',
    );
    final stages = <ReconnectStage>[];
    controller.addListener(() {
      final stage = controller.state.reconnect?.stage;
      if (stage != null && (stages.isEmpty || stages.last != stage)) {
        stages.add(stage);
      }
    });
    return (
      controller: controller,
      credentials: credentials,
      api: api,
      stages: stages,
    );
  }

  test('validates the saved token first and restores online', () async {
    final before = DateTime.now().millisecondsSinceEpoch;
    final env = create(lastOnlineAt: before - 60000);
    env.controller.value = env.controller.state.copyWith(hasOssCache: true);
    env.api.userInfoResults.add(_user);

    final restored = await env.controller.reconnect();

    expect(restored, isTrue);
    expect(env.api.loginCalls, 0);
    expect(env.controller.state.status, AccountStatus.online);
    expect(env.controller.state.reconnect, isNull);
    expect(env.controller.state.hasOssCache, isTrue);
    expect(env.controller.state.lastOnlineAt, greaterThanOrEqualTo(before));
    expect(env.controller.api, same(env.api));
    expect(env.credentials.saves, 1);
    expect(env.credentials.stored!.lastOnlineAt, greaterThanOrEqualTo(before));
    expect(env.stages, [ReconnectStage.checkingSession]);
  });

  test('falls back to API selection and password login with stages', () async {
    final env = create();
    env.api.userInfoResults.add(const GvboardApiException('timeout'));
    env.api.loginResults.add(
      const GvboardAuthResult(token: 'new', isAdmin: false),
    );
    env.api.userInfoResults.add(_user);

    final restored = await env.controller.reconnect();

    expect(restored, isTrue);
    expect(env.api.loginCalls, 1);
    expect(env.credentials.stored!.token, 'new');
    expect(env.controller.state.status, AccountStatus.online);
    expect(env.stages, [
      ReconnectStage.checkingSession,
      ReconnectStage.switchingApi,
      ReconnectStage.signingIn,
      ReconnectStage.loadingUser,
    ]);
  });

  test('logs in directly when no token was saved', () async {
    final env = create(token: null);
    env.api.loginResults.add(
      const GvboardAuthResult(token: 'new', isAdmin: false),
    );
    env.api.userInfoResults.add(_user);

    final restored = await env.controller.reconnect();

    expect(restored, isTrue);
    expect(env.api.loginCalls, 1);
    expect(env.stages, [
      ReconnectStage.checkingSession,
      ReconnectStage.signingIn,
      ReconnectStage.loadingUser,
    ]);
  });

  test(
    'keeps offline state even past max days and reports the failure when still unreachable',
    () async {
      final env = create(lastOnlineAt: 1);
      env.api.userInfoResults.add(const GvboardApiException('timeout'));

      final restored = await env.controller.reconnect();

      expect(restored, isFalse);
      expect(env.controller.state.status, AccountStatus.offline);
      expect(env.controller.state.reconnect, isNull);
      expect(env.controller.state.isOffline, isTrue);
      expect(env.controller.state.isReady, isTrue);
      expect(env.controller.state.user, _user);
      expect(env.stages, [
        ReconnectStage.checkingSession,
        ReconnectStage.switchingApi,
        ReconnectStage.signingIn,
        ReconnectStage.refreshingOss,
      ]);
      expect(env.credentials.saves, 0);
    },
  );

  test('authentication-shaped failure keeps the offline screen', () async {
    final env = create();
    env.api.userInfoResults.add(
      const GvboardApiException('unauthorized', statusCode: 401),
    );
    env.api.loginResults.add(
      const GvboardApiException('邮箱或密码错误', statusCode: 400),
    );

    final restored = await env.controller.reconnect();

    expect(restored, isFalse);
    expect(env.controller.state.status, AccountStatus.offline);
    expect(env.controller.state.isReady, isTrue);
    expect(env.controller.state.reconnect, isNull);
    expect(env.controller.state.user, _user);
  });

  test('login errors keep the offline screen', () async {
    for (final error in const [
      GvboardApiException('请求过于频繁，请稍后再试', statusCode: 429),
      GvboardApiException('密码必须大于 8 个字符', statusCode: 422),
      GvboardApiException('not found', statusCode: 404),
    ]) {
      final env = create();
      env.api.userInfoResults.add(
        const GvboardApiException('unauthorized', statusCode: 401),
      );
      env.api.loginResults.add(error);

      final restored = await env.controller.reconnect();

      expect(restored, isFalse);
      expect(env.controller.state.status, AccountStatus.offline);
      expect(env.controller.state.isReady, isTrue);
    }
  });

  test('a failed config does not stop another config from restoring', () async {
    final configA = _config();
    final configB = OssConfig.fromJson({
      'schema_version': 1,
      'oss_id': 'backup',
      'brand': {'name': 'GVBoard'},
      'apis': [
        {'id': 'main', 'base_url': 'https://backup.example.com'},
      ],
      'offline': {'enabled': true, 'max_days': 7},
    });
    final credentials = _MemoryCredentials((
      email: 'user@example.com',
      password: 'password',
      token: 'token',
      ossId: 'test',
      apiId: 'main',
      lastOnlineAt: DateTime.now().millisecondsSinceEpoch,
    ));
    final apiA = _FakeApi(configA)
      ..userInfoResults.add(
        const GvboardApiException('unauthorized', statusCode: 401),
      )
      ..loginResults.add(
        const GvboardApiException('bad password', statusCode: 401),
      );
    final apiB = _FakeApi(configB)..userInfoResults.add(_user);
    final controller = AccountController(
      credentials: credentials,
      ossRepository: _FakeOssRepository([configA, configB]),
      apiFactory: (config) => config.ossId == 'test' ? apiA : apiB,
    );
    addTearDown(controller.dispose);
    await controller.refreshOss();
    controller.value = AccountState(
      status: AccountStatus.offline,
      oss: configA,
      user: _user,
    );

    final restored = await controller.reconnect();

    expect(restored, isTrue);
    expect(apiA.loginCalls, 1);
    expect(controller.state.status, AccountStatus.online);
    expect(credentials.stored!.token, 'token');
  });

  test('logout invalidates an in-flight reconnect', () async {
    final env = create();
    final gate = Completer<void>();
    final started = Completer<void>();
    env.api
      ..userInfoGate = gate
      ..userInfoStarted = started
      ..userInfoResults.add(_user);

    final pending = env.controller.reconnect();
    await started.future;
    await env.controller.logout();
    expect(env.controller.state.status, AccountStatus.unauthenticated);

    gate.complete();
    expect(await pending, isFalse);
    expect(env.controller.state.status, AccountStatus.unauthenticated);
    expect(env.controller.state.isReady, isFalse);
    expect(env.credentials.stored, isNull);
    expect(env.credentials.saves, 0);
  });

  test('logout keeps cached OSS configuration', () async {
    final env = create();
    final repository = OssRepository();
    await repository.saveCached([_config()]);

    await env.controller.logout();
    expect(env.controller.state.status, AccountStatus.unauthenticated);
    expect(env.controller.state.oss?.ossId, 'test');
    expect((await repository.loadCached()).single.ossId, 'test');
  });

  test(
    'direct login still works after logging out from the offline screen',
    () async {
      final env = create();
      await env.controller.logout();
      expect(env.controller.state.status, AccountStatus.unauthenticated);

      env.api.loginResults.add(
        const GvboardAuthResult(token: 'fresh-token', isAdmin: false),
      );
      env.api.userInfoResults.add(_user);
      await env.controller.login('user@example.com', 'password');

      expect(env.controller.state.status, AccountStatus.online);
      expect(env.controller.api, same(env.api));
      expect(env.credentials.stored!.token, 'fresh-token');
    },
  );

  test('concurrent reconnects share one in-flight attempt', () async {
    final env = create();
    final gate = Completer<void>();
    env.api.userInfoGate = gate;
    env.api.userInfoResults.add(_user);

    final first = env.controller.reconnect(trigger: ReconnectTrigger.manual);
    final second = env.controller.reconnect(trigger: ReconnectTrigger.auto);
    expect(env.controller.state.reconnect!.trigger, ReconnectTrigger.manual);

    gate.complete();
    expect(await Future.wait([first, second]), [true, true]);
    expect(env.controller.state.status, AccountStatus.online);
    expect(env.api.userInfoResults, isEmpty);
  });
  test(
    'refresh replaces bundled fallback with fresh remote configuration',
    () async {
      final remote = OssConfig.fromJson({
        'schema_version': 1,
        'oss_id': 'remote',
        'brand': {'name': 'GVBoard'},
        'apis': [
          {'id': 'remote-api', 'base_url': 'https://remote.example.com'},
        ],
        'offline': {'enabled': true, 'max_days': 7},
      });
      final fallbackConfig = OssConfig.fromJson({
        'schema_version': 1,
        'oss_id': 'com.follow.gvboard.fallback',
        'brand': {'name': 'GVBoard'},
        'apis': [
          {'id': 'fallback-api', 'base_url': 'https://fallback.example.com'},
        ],
        'offline': {'enabled': true, 'max_days': 7},
      });
      final credentials = _MemoryCredentials(null);
      final controller = AccountController(
        credentials: credentials,
        ossRepository: _FakeOssRepository([remote, fallbackConfig]),
      );
      addTearDown(controller.dispose);
      controller.value = AccountState(
        status: AccountStatus.unauthenticated,
        oss: fallbackConfig,
      );

      await controller.refreshOss();

      expect(controller.state.oss?.ossId, 'remote');
    },
  );

  test(
    'failed remote refresh keeps the current remote configuration',
    () async {
      final config = _config();
      final credentials = _MemoryCredentials(null);
      final controller = AccountController(
        credentials: credentials,
        ossRepository: _FakeOssRepository(),
      );
      addTearDown(controller.dispose);
      controller.value = AccountState(
        status: AccountStatus.unauthenticated,
        oss: config,
      );

      await controller.refreshOss();

      expect(controller.state.oss?.ossId, config.ossId);
    },
  );
}
