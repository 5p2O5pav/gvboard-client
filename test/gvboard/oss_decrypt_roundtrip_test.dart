import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:gvboard/common/auth_activity.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:flutter_test/flutter_test.dart';

// 与 test/fixtures/oss_roundtrip.oss 生成时使用的密钥一致（仅测试用途）。
const _fixtureKey = 'MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=';

const _configText = '''
{
  "schema_version": 1,
  "oss_id": "roundtrip",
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
  "network": { "api_timeout_seconds": 10, "api_retry_count": 1 }
}
''';

/// 与 `tool/encrypt_oss.dart` 完全一致的加密方式：
/// AES-256-GCM，随机 12 字节 nonce，输出 nonce||cipher||tag 的 Base64。
Future<String> _encryptLikeTool(String plain, String keyText) async {
  final key = SecretKey(base64.decode(keyText));
  final box = await AesGcm.with256bits().encrypt(
    utf8.encode(plain),
    secretKey: key,
  );
  return base64.encode(box.concatenation());
}

void main() {
  test('按工具方案加密的配置可以被客户端解密（round-trip）', () async {
    final repository = OssRepository();
    final encoded = await _encryptLikeTool(_configText, _fixtureKey);

    final config = await repository.decryptOssPayload(encoded, _fixtureKey);

    expect(config.ossId, 'roundtrip');
    expect(config.brand.name, 'Fixture');
    expect(config.apis.single.baseUrl, 'https://api.example.com');
    expect(config.offline.maxDays, 7);
  });

  test('tool/encrypt_oss.dart 生成的 fixture 可以被客户端解密', () async {
    final repository = OssRepository();
    final encoded = await File(
      'test/fixtures/oss_roundtrip.oss',
    ).readAsString();

    final config = await repository.decryptOssPayload(encoded, _fixtureKey);

    expect(config.ossId, 'roundtrip-fixture');
    expect(config.apis.single.id, 'primary');
    expect(config.network.apiTimeoutSeconds, 10);
  });

  test('密钥不匹配时报解密失败而不是崩溃', () async {
    final repository = OssRepository();
    final encoded = await _encryptLikeTool(_configText, _fixtureKey);

    await expectLater(
      repository.decryptOssPayload(encoded, base64.encode(List.filled(32, 7))),
      throwsA(
        isA<OssConfigException>().having(
          (error) => error.kind,
          'kind',
          AuthFailureKind.decrypt,
        ),
      ),
    );
  });

  test('非 Base64 内容报格式错误', () async {
    final repository = OssRepository();

    await expectLater(
      repository.decryptOssPayload('这不是 base64!!!', _fixtureKey),
      throwsA(
        isA<OssConfigException>().having(
          (error) => error.kind,
          'kind',
          AuthFailureKind.format,
        ),
      ),
    );
  });

  test('过短的密文报长度无效', () async {
    final repository = OssRepository();

    await expectLater(
      repository.decryptOssPayload(base64.encode(List.filled(20, 1)), _fixtureKey),
      throwsA(
        isA<OssConfigException>().having(
          (error) => error.message,
          'message',
          '加密 OSS 配置长度无效',
        ),
      ),
    );
  });
}
