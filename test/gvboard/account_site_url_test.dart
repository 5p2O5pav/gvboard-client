import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:gvboard/providers/account.dart';
import 'package:gvboard/views/account.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

/// 用真实 [GvboardApi] 走完整 HTTP 链路，验证邀请链接的站点网址回退拼接：
/// OSS `invite_url` 留空时应使用后端"站点网址"（/site 的 site.url）。
class _PathAdapter implements HttpClientAdapter {
  _PathAdapter(this.responses);

  final Map<String, ResponseBody> responses;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final response = responses[options.uri.path];
    if (response == null) {
      return ResponseBody.fromString('{"msg":"not found"}', 404);
    }
    return response;
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(String body) => ResponseBody.fromString(
  body,
  200,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

OssConfig _config() => const OssConfig(
  schemaVersion: 1,
  ossId: 'test',
  brand: OssBrand(name: 'Test'),
  apis: [OssApiEndpoint(id: 'main', baseUrl: 'https://api.example.com')],
  customerService: OssCustomerService(type: 'web', url: ''),
  offline: OssOfflinePolicy(enabled: false, maxDays: 7),
  clientUpdate: OssClientUpdate(
    latestVersion: '',
    minimumVersion: '',
    updateUrl: '',
    releaseNotes: '',
  ),
  network: OssNetworkPolicy(apiTimeoutSeconds: 1, apiRetryCount: 0),
);

class _Account extends AccountController {
  _Account(this.api) {
    value = const AccountState(status: AccountStatus.online);
  }

  @override
  final GvboardApi api;
}

const _siteBody =
    '{"data":{"site":{"name":"GVBoard","url":"https://panel.example"},'
    '"register":{"closed":false,"email_code":false,'
    '"invite_required":false,"email_suffixes":[],"captcha_key":""}}}';

const _inviteBody =
    '{"data":{"codes":[{"code":"DEMO1234","pv":5}],'
    '"stat":{"invitees":3,"total_commission":1234,'
    '"pending_commission":120,"commission_rate":30,'
    '"commission_balance":800}}}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('GvboardApi.siteUrl 读取后端站点网址', () async {
    final adapter = _PathAdapter({'/site': _json(_siteBody)});
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    expect(await api.siteUrl(), 'https://panel.example');
    expect(adapter.requests.single.uri.path, '/site');
  });

  test('后端站点网址未填写时邀请链接回退为裸邀请码', () async {
    final adapter = _PathAdapter({
      '/site': _json('{"data":{"site":{"name":"X","url":""},"register":{}}}'),
    });
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    expect(await api.siteUrl(), '');
  });

  testWidgets('账号页用后端站点网址拼接邀请链接', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(415, 680);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final adapter = _PathAdapter({
      '/site': _json(_siteBody),
      '/user/invite': _json(_inviteBody),
      '/user/plans': _json('{"data":[]}'),
    });
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    await tester.pumpWidget(
      TestApp(
        overrides: [accountProvider.overrideWithValue(_Account(api))],
        child: const AccountView(),
      ),
    );
    await tester.pumpAndSettle();
    // 邀请链接自动用第一个码 + 后端站点网址拼接。
    expect(
      find.text('https://panel.example/#/register?code=DEMO1234'),
      findsOneWidget,
    );
    expect(
      adapter.requests.map((request) => request.uri.path),
      containsAll(['/user/invite', '/user/plans', '/site']),
    );
  });
}
