import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:flutter_test/flutter_test.dart';

class _SequenceAdapter implements HttpClientAdapter {
  _SequenceAdapter(this.responses);

  final List<ResponseBody> responses;
  var calls = 0;
  final requests = <RequestOptions>[];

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

OssConfig _config({int apiCount = 1}) {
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

void main() {
  test('空 token 不发送 Authorization 头', () async {
    final adapter = _SequenceAdapter([
      _json('{"data":{"pending_orders":0,"open_tickets":0,"invitees":0}}'),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    api.token = '';
    await api.userStat();
    expect(adapter.requests.single.headers.containsKey('Authorization'), isFalse);
  });

  test('非空 token 发送 Authorization 头', () async {
    final adapter = _SequenceAdapter([
      _json('{"data":{"pending_orders":0,"open_tickets":0,"invitees":0}}'),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    api.token = 'token-1';
    await api.userStat();
    expect(
      adapter.requests.single.headers['Authorization'],
      'Bearer token-1',
    );
  });

  test('envelope data 为 null 时抛 GvboardApiException 并继续 failover', () async {
    final adapter = _SequenceAdapter([
      _json('{"data":null}'),
      _json('{"data":{"pending_orders":1,"open_tickets":2,"invitees":3}}'),
    ]);
    final api = GvboardApi(
      _config(apiCount: 2),
      dio: Dio()..httpClientAdapter = adapter,
    );
    api.token = 'token-1';

    final stat = await api.userStat();

    expect(stat.pendingOrders, 1);
    expect(stat.openTickets, 2);
    expect(stat.invitees, 3);
    expect(adapter.calls, 2, reason: 'data 为 null 的线路应被跳过并尝试下一条');
  });
}
