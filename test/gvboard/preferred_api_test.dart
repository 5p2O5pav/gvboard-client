import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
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

class _SequenceAdapter implements HttpClientAdapter {
  _SequenceAdapter(this.responses);

  final List<ResponseBody> responses;
  final requests = <RequestOptions>[];
  var calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return responses[calls++];
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(String body, [int status = 200]) {
  return ResponseBody.fromString(
    body,
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

OssConfig _config() => const OssConfig(
  schemaVersion: 1,
  ossId: 'test',
  brand: OssBrand(name: 'Test'),
  apis: [
    OssApiEndpoint(id: 'api0', baseUrl: 'https://api0.test'),
    OssApiEndpoint(id: 'api1', baseUrl: 'https://api1.test'),
  ],
  customerService: OssCustomerService(type: 'web', url: ''),
  offline: OssOfflinePolicy(enabled: true, maxDays: 7),
  clientUpdate: OssClientUpdate(
    latestVersion: '',
    minimumVersion: '',
    updateUrl: '',
    releaseNotes: '',
  ),
  network: OssNetworkPolicy(apiTimeoutSeconds: 1, apiRetryCount: 0),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'login tries preferred API first then remaining configured APIs',
    () async {
      final adapter = _SequenceAdapter([
        _json('{"msg":"not found"}', 404),
        _json('{"data":{"token":"new-token","is_admin":false}}'),
        _json(
          '{"data":{"id":1,"email":"user@example.com","balance":0,'
          '"commission_balance":0,"subscription_limit":1,"created_at":0}}',
        ),
      ]);
      final config = _config();
      final credentials = _MemoryCredentials();
      final controller = AccountController(
        credentials: credentials,
        apiFactory: (config) =>
            GvboardApi(config, dio: Dio()..httpClientAdapter = adapter),
      );
      addTearDown(controller.dispose);
      controller.value = AccountState(
        status: AccountStatus.unauthenticated,
        oss: config,
      );
      controller.recordPreferredApi('test', 'api1');

      await controller.login('user@example.com', 'password123');

      expect(adapter.requests.map((request) => request.uri.host), [
        'api1.test',
        'api0.test',
        'api0.test',
      ]);
      expect(adapter.requests[0].uri.path, '/auth/login');
      expect(adapter.requests[1].uri.path, '/auth/login');
      expect(adapter.requests[2].uri.path, '/user/info');
      expect(controller.preferredApiIdFor('test'), 'api0');
      expect(credentials.stored?.apiId, 'api0');
      expect(controller.state.status, AccountStatus.online);
    },
  );

  test(
    'login business error on preferred API stops without trying others',
    () async {
      final adapter = _SequenceAdapter([
        _json('{"msg":"邮箱或密码错误"}', 401),
        _json('{"data":{"token":"should-not-be-used","is_admin":false}}'),
      ]);
      final config = _config();
      final credentials = _MemoryCredentials();
      final controller = AccountController(
        credentials: credentials,
        apiFactory: (config) =>
            GvboardApi(config, dio: Dio()..httpClientAdapter = adapter),
      );
      addTearDown(controller.dispose);
      controller.value = AccountState(
        status: AccountStatus.unauthenticated,
        oss: config,
      );
      controller.recordPreferredApi('test', 'api1');

      await expectLater(
        controller.login('user@example.com', 'wrong-password'),
        throwsA(
          isA<GvboardApiException>().having(
            (error) => error.message,
            'message',
            '邮箱或密码错误',
          ),
        ),
      );

      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.host, 'api1.test');
      expect(controller.preferredApiIdFor('test'), 'api1');
      expect(credentials.stored, isNull);
      expect(controller.state.status, AccountStatus.unauthenticated);
    },
  );
}
