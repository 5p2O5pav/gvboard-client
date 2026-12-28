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

class _StatFakeApi extends GvboardApi {
  _StatFakeApi(super.config);

  int statCalls = 0;
  bool failNextStat = false;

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

  @override
  Future<GvboardUserStat> userStat() async {
    statCalls++;
    if (failNextStat) {
      throw const GvboardApiException('stat unavailable');
    }
    return const GvboardUserStat(pendingOrders: 1, openTickets: 2, invitees: 3);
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

_AccountController _controller() {
  SharedPreferences.setMockInitialValues({});
  final api = _StatFakeApi(_config());
  final controller = _AccountController(
    api: api,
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
  return controller;
}

class _AccountController extends AccountController {
  _AccountController({
    required _StatFakeApi api,
    required super.credentials,
    required super.ossRepository,
  }) : _api = api,
       super(apiFactory: (_) => api);

  final _StatFakeApi _api;

  @override
  GvboardApi requireApi() => _api;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dashboardStat 请求失败后再次调用应重新发起请求而不是抛空指针', () async {
    final controller = _controller();
    await controller.initialize();
    await controller.initialOnlineAttempt;

    // 第一次调用：模拟网络故障，userStat() 失败且无本地缓存。
    final api = controller.api as _StatFakeApi;
    api.failNextStat = true;
    await expectLater(controller.dashboardStat(), throwsA(anything));

    // 第二次调用：网络已恢复。当前实现会把 _dashboardStatFuture 置 null
    // 但保留 _dashboardStatEmail，导致 `return _dashboardStatFuture!`
    // 对 null 断言抛 TypeError。
    api.failNextStat = false;
    final stat = await controller.dashboardStat();

    expect(stat.invitees, 3);
    expect(api.statCalls, 2);
  });
}
