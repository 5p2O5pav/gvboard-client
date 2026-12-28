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
  _FakeOssRepository(this.configs);

  final List<OssConfig> configs;

  @override
  Future<List<OssConfig>> loadBundledOrCached({
    AuthActivityCallback? onActivity,
  }) async => configs;

  @override
  Future<List<OssConfig>> loadCached({
    AuthActivityCallback? onActivity,
    bool reportMissing = true,
  }) async => configs;

  @override
  Future<List<OssConfig>> refreshBundled({
    AuthActivityCallback? onActivity,
  }) async => configs;
}

class _LogoutFakeApi extends GvboardApi {
  _LogoutFakeApi(super.config);

  final removedSessionIds = <String>[];
  bool failRemove = false;
  int sessionsCalls = 0;

  @override
  Future<List<GvboardSession>> sessions() async {
    sessionsCalls++;
    return [
      const GvboardSession(
        id: 'session-old',
        ip: '',
        userAgent: '',
        loginAt: 0,
        current: false,
      ),
      const GvboardSession(
        id: 'session-current',
        ip: '',
        userAgent: '',
        loginAt: 0,
        current: true,
      ),
    ];
  }

  @override
  Future<void> removeSession(String id) async {
    removedSessionIds.add(id);
    if (failRemove) {
      throw const GvboardApiException('boom');
    }
  }

  @override
  Future<GvboardAuthResult> login(
    String email,
    String password, {
    bool failover = true,
    AuthActivityCallback? onActivity,
  }) async {
    return const GvboardAuthResult(token: 'token-1', isAdmin: false);
  }

  @override
  Future<GvboardUserInfo> userInfo() async {
    return const GvboardUserInfo(
      id: 1,
      email: 'user@example.com',
      balance: 0,
      commissionBalance: 0,
      subscriptionLimit: 0,
      createdAt: 0,
    );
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

class _AccountController extends AccountController {
  _AccountController({
    required _LogoutFakeApi api,
    required super.credentials,
    required super.ossRepository,
  }) : _api = api,
       super(apiFactory: (_) => api);

  final _LogoutFakeApi _api;

  @override
  GvboardApi requireApi() => _api;
}

Future<_AccountController> _onlineController() async {
  SharedPreferences.setMockInitialValues({});
  final controller = _AccountController(
    api: _LogoutFakeApi(_config()),
    credentials: _MemoryCredentials((
      email: 'user@example.com',
      password: 'password',
      token: 'token-1',
      ossId: 'test',
      apiId: null,
      lastOnlineAt: DateTime.now().millisecondsSinceEpoch,
    )),
    ossRepository: _FakeOssRepository([_config()]),
  );
  await controller.initialize();
  await controller.initialOnlineAttempt;
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('logout 会尽力吊销当前会话', () async {
    final controller = await _onlineController();
    final api = controller.api as _LogoutFakeApi;

    await controller.logout();
    await pumpEventQueue();

    expect(api.removedSessionIds, ['session-current']);
    expect(controller.state.status, AccountStatus.unauthenticated);
    expect(controller.api, isNull);
  });

  test('吊销通知失败不影响本地退出', () async {
    final controller = await _onlineController();
    final api = controller.api as _LogoutFakeApi;
    api.failRemove = true;

    await controller.logout();
    await pumpEventQueue();

    expect(api.removedSessionIds, ['session-current']);
    expect(controller.state.status, AccountStatus.unauthenticated);
  });
}
