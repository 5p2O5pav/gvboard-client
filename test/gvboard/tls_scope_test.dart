import 'dart:convert';
import 'dart:io';

import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gvboard/common/request.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:gvboard/state.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// 无条件放行坏证书的 HttpOverrides，模拟用户关闭“校验证书”开关后的全局行为。
class _AlwaysBypassOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = (_, _, _) => true;
    return client;
  }
}

const _fixtureKey = 'MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=';

const _ossConfigText = '''
{
  "schema_version": 1,
  "oss_id": "tls-scope",
  "website_url": "https://example.com",
  "brand": { "name": "Fixture", "short_name": "FX", "logo_url": "" },
  "apis": [
    { "id": "primary", "base_url": "https://api.example.com", "priority": 1 }
  ],
  "customer_service": { "type": "web", "url": "https://cs.example.com" },
  "offline": { "enabled": true, "max_days": 7 },
  "client_update": {
    "latest_version": "",
    "minimum_version": "",
    "update_url": "",
    "release_notes": ""
  },
  "network": { "api_timeout_seconds": 2, "api_retry_count": 0 }
}
''';

Future<String> _encryptLikeTool(String plain, String keyText) async {
  final box = await AesGcm.with256bits().encrypt(
    utf8.encode(plain),
    secretKey: SecretKey(base64.decode(keyText)),
  );
  return base64.encode(box.concatenation());
}

OssConfig _config(String baseUrl) {
  return OssConfig(
    schemaVersion: 1,
    ossId: 'test',
    brand: const OssBrand(name: 'Test'),
    apis: [OssApiEndpoint(id: 'local', baseUrl: baseUrl)],
    customerService: const OssCustomerService(type: 'web', url: ''),
    offline: const OssOfflinePolicy(enabled: true, maxDays: 7),
    clientUpdate: const OssClientUpdate(
      latestVersion: '',
      minimumVersion: '',
      updateUrl: '',
      releaseNotes: '',
    ),
    network: const OssNetworkPolicy(apiTimeoutSeconds: 2, apiRetryCount: 0),
  );
}

void main() {
  late HttpServer server;
  late String baseUrl;
  late Future<String> encryptedOss;

  setUpAll(() async {
    encryptedOss = _encryptLikeTool(_ossConfigText, _fixtureKey);
    final context = SecurityContext()
      ..useCertificateChain('test/fixtures/tls/cert.pem')
      ..usePrivateKey('test/fixtures/tls/key.pem');
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    server.listen((request) async {
      final body = request.uri.path == '/config.oss'
          ? await encryptedOss
          : '{"data":{"pending_orders":0,"open_tickets":0,"invitees":0}}';
      request.response.headers.contentType = ContentType.json;
      request.response.statusCode = 200;
      request.response.write(body);
      await request.response.close();
    });
    baseUrl = 'https://127.0.0.1:${server.port}';
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  setUp(() {
    // 安装全局旁路：修复前所有 HttpClient（含 Dio 默认适配器）都会放行自签证书。
    HttpOverrides.global = _AlwaysBypassOverrides();
  });

  tearDown(() {
    HttpOverrides.global = null;
  });

  test('对照：全局旁路生效时普通 HttpClient 可以访问自签站点', () async {
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('$baseUrl/site'));
    final response = await request.close();
    expect(response.statusCode, 200);
  });

  test('createVerifiedHttpClient 产出的客户端即使全局旁路生效也强制校验', () async {
    final client = createVerifiedHttpClient();
    await expectLater(
      () async {
        final request = await client.getUrl(Uri.parse('$baseUrl/site'));
        await request.close();
      }(),
      throwsA(
        predicate(
          (Object error) =>
              '$error'.toLowerCase().contains('handshake'),
          '应为 TLS 握手失败',
        ),
      ),
    );
  });

  test('GvboardApi 默认客户端接线到强制校验工厂', () {
    final api = GvboardApi(_config(baseUrl));
    final adapter = api.dio.httpClientAdapter;
    expect(adapter, isA<IOHttpClientAdapter>());
    expect(
      identical(
        (adapter as IOHttpClientAdapter).createHttpClient,
        createVerifiedHttpClient,
      ),
      isTrue,
      reason: '登录/API 通道必须使用清空了全局旁路的客户端工厂',
    );
  });

  test('OssRepository 默认客户端接线到强制校验工厂', () {
    final repository = OssRepository(remoteUrls: const <String>[]);
    final adapter = repository.dio.httpClientAdapter;
    expect(adapter, isA<IOHttpClientAdapter>());
    expect(
      identical(
        (adapter as IOHttpClientAdapter).createHttpClient,
        createVerifiedHttpClient,
      ),
      isTrue,
      reason: 'OSS 通道必须使用清空了全局旁路的客户端工厂',
    );
  });

  test('登录/API 通道即使全局旁路生效也强制校验证书', () async {
    final api = GvboardApi(_config(baseUrl));
    api.token = 'token-1';
    await expectLater(api.userStat(), throwsA(isA<Object>()));
  });

  test('OSS 通道即使全局旁路生效也强制校验证书', () async {
    final repository = OssRepository(remoteUrls: ['$baseUrl/config.oss']);
    await expectLater(repository.refreshBundled(), throwsA(isA<Object>()));
  });

  test('订阅下载通道即使全局旁路生效也强制校验证书', () async {
    // globalState.ua 在 findProxy 回调里被读取，测试环境补齐其依赖。
    globalState.container = ProviderContainer();
    globalState.packageInfo = PackageInfo(
      appName: 'test',
      packageName: 'test',
      version: '1.0.0',
      buildNumber: '1',
    );
    await expectLater(
      request.getTextResponseForUrl('$baseUrl/subscription'),
      throwsA(
        predicate(
          (Object error) => '$error'.toLowerCase().contains('handshake'),
          '应为 TLS 握手失败而不是其他错误',
        ),
      ),
    );
  });
}
