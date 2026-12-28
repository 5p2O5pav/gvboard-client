import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:flutter_test/flutter_test.dart';

/// 支持按调用序号挂起的适配器，用于确定性地构造并发交错。
class _GatedAdapter implements HttpClientAdapter {
  _GatedAdapter(this.responses);

  final List<ResponseBody> responses;
  final gates = <int, Completer<void>>{};
  var calls = 0;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final call = calls;
    requests.add(options);
    calls++;
    final gate = gates[call];
    if (gate != null) {
      await gate.future;
    }
    return responses[call];
  }

  @override
  void close({bool force = false}) {}
}

OssConfig _config({int apiCount = 2}) {
  return OssConfig(
    schemaVersion: 1,
    ossId: 'test',
    brand: const OssBrand(name: 'Test'),
    apis: [
      for (var index = 0; index < apiCount; index++)
        OssApiEndpoint(id: 'api$index', baseUrl: 'https://api$index.test'),
    ],
    customerService: const OssCustomerService(type: 'web', url: ''),
    offline: const OssOfflinePolicy(enabled: true, maxDays: 7),
    clientUpdate: const OssClientUpdate(
      latestVersion: '',
      minimumVersion: '',
      updateUrl: '',
      releaseNotes: '',
    ),
    network: const OssNetworkPolicy(apiTimeoutSeconds: 1, apiRetryCount: 0),
  );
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

const _statBody = '{"data":{"pending_orders":1,"open_tickets":2,"invitees":3}}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('并发请求失败后不应覆盖成功请求记录的优选线路', () async {
    final gate = Completer<void>();
    final adapter = _GatedAdapter([
      _json('{"data":null}', 500), // 请求 B 在 api1 上挂起，最终失败
      _json('{"data":null}', 500), // 请求 C 在 api1 上立即失败
      _json(_statBody), // 请求 C 切到 api0 成功
      _json('{"data":null}', 500), // 请求 B 切到 api0 也失败
    ])..gates[0] = gate;
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    api.token = 'token-1';
    // 上一次成功的线路是 api1。
    api.selectApi('api1');

    // 请求 B 从 api1 开始，挂起在网关上。
    final futureB = api.userStat();
    while (adapter.calls < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(adapter.requests.first.uri.host, 'api1.test');

    // 请求 C 同样从 api1 开始：api1 失败后切到 api0 成功。
    final statC = await api.userStat();
    expect(statC.invitees, 3);
    expect(adapter.calls, 3);

    // 释放 B：api1 失败 → api0 也失败 → 整体失败。
    gate.complete();
    await expectLater(futureB, throwsA(isA<GvboardApiException>()));

    // 失败的 B 不得把 C 成功写入的优选线路（api0）覆盖回 api1。
    expect(api.currentApiId, 'api0');
  });
}
