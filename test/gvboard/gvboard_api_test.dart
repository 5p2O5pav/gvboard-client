import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:gvboard/common/auth_activity.dart';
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

OssConfig _config({int retries = 1, int apiCount = 1}) {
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
    network: OssNetworkPolicy(apiTimeoutSeconds: 1, apiRetryCount: retries),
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
  test('reads native registration flags and normalizes email suffixes', () async {
    final adapter = _SequenceAdapter([
      _json(
        '{"data":{"register":{"closed":true,"email_code":true,"email_suffixes":["@qq.com","gmail.com"],"invite_required":true,"captcha_key":" site-key "}}}',
      ),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    final settings = await api.registrationOptions();
    expect(settings.suffixes, ['qq.com', 'gmail.com']);
    expect(settings.emailCode, isTrue);
    expect(settings.inviteRequired, isTrue);
    expect(settings.closed, isTrue);
    expect(settings.captchaKey, 'site-key');
    expect(adapter.requests.single.uri.path, '/site');
  });

  test('reads embedded registration settings after an HTML 404', () async {
    final adapter = _SequenceAdapter([
      ResponseBody.fromString('<h1>Not found</h1>', 404),
      ResponseBody.fromString(
        '<script>window.APP_CONFIG={"register":{"email_code":false,"email_suffixes":[]}};</script>',
        200,
      ),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    final settings = await api.registrationOptions();
    expect(settings.suffixes, isEmpty);
    expect(settings.emailCode, isFalse);
    expect(settings.closed, isFalse);
    expect(settings.captchaKey, isEmpty);
    expect(adapter.requests.last.uri.origin, 'https://api0.test');
  });

  test(
    'iterates /site API lines on 404 and reports progress without ping',
    () async {
      final adapter = _SequenceAdapter([
        _json('{"msg":"not found"}', 404),
        _json('{"data":{"register":{"email_suffixes":["mail.example.com"]}}}'),
      ]);
      final events = <AuthActivity>[];
      final api = GvboardApi(
        _config(retries: 2, apiCount: 2),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final settings = await api.registrationOptions(onActivity: events.add);

      expect(settings.suffixes, ['mail.example.com']);
      expect(adapter.requests.map((r) => r.uri.host), [
        'api0.test',
        'api1.test',
      ]);
      expect(events.map((event) => event.type), [
        AuthActivityType.siteAttempt,
        AuthActivityType.siteFailureRetryNext,
        AuthActivityType.siteAttempt,
      ]);
      expect(events.first.attempt, 1);
      expect(events.first.total, 2);
      expect(events[1].failure?.statusCode, 404);
      expect(events.last.attempt, 2);
    },
  );

  test('iterates login API lines on 404 and reports route failures', () async {
    final adapter = _SequenceAdapter([
      _json('{"msg":"not found"}', 404),
      _json('{"data":{"token":"t","is_admin":false}}'),
    ]);
    final events = <AuthActivity>[];
    final api = GvboardApi(
      _config(retries: 1, apiCount: 2),
      dio: Dio()..httpClientAdapter = adapter,
    );

    final result = await api.login(
      'user@example.com',
      'password123',
      onActivity: events.add,
    );

    expect(result.token, 't');
    expect(adapter.requests.map((r) => r.uri.host), ['api0.test', 'api1.test']);
    expect(
      events.where((event) => event.type == AuthActivityType.authAttempt),
      hasLength(2),
    );
    expect(
      events.any(
        (event) =>
            event.type == AuthActivityType.authFailureRetryNext &&
            event.failure?.statusCode == 404,
      ),
      isTrue,
    );
  });

  test(
    'opens the selected order and posts cancellation on its native route',
    () async {
      final adapter = _SequenceAdapter([
        _json('{"data":{"trade_no":"A123","status":0,"plan":{"name":"Demo"}}}'),
        _json('{"data":true}'),
      ]);
      final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter)
        ..token = 'demo-token';
      expect(GvboardOrder.fromJson(await api.order('A123')).planName, 'Demo');
      await api.cancelOrder('A123');
      expect(adapter.requests.map((r) => (r.method, r.uri.path)), [
        ('GET', '/user/orders/A123'),
        ('POST', '/user/orders/A123/cancel'),
      ]);
    },
  );

  test('forwards immediate renewal mode into order creation', () async {
    final adapter = _SequenceAdapter([_json('{"data":"T123"}')]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);
    await api.createOrder({
      'plan_id': 8,
      'period': 'month_price',
      'subscription_id': 3,
      'immediate': true,
    });
    final data = adapter.requests.single.data as Map<String, dynamic>;
    expect(data['subscription_id'], 3);
    expect(data['immediate'], isTrue);
  });
  test('retries the current API before failing over', () async {
    final adapter = _SequenceAdapter([
      _json('{}', 503),
      _json('{"data":{"email":"user@example.com"}}'),
    ]);
    final api = GvboardApi(
      _config(retries: 1),
      dio: Dio()..httpClientAdapter = adapter,
    );

    expect((await api.userInfo()).email, 'user@example.com');
    expect(adapter.calls, 2);
  });

  test('does not fail over on an authentication error', () async {
    final adapter = _SequenceAdapter([
      _json('{"message":"密码错误"}', 401),
      _json('{"data":{"email":"user@example.com"}}'),
    ]);
    final api = GvboardApi(
      _config(retries: 2, apiCount: 2),
      dio: Dio()..httpClientAdapter = adapter,
    );

    await expectLater(api.userInfo(), throwsA(isA<GvboardApiException>()));
    expect(adapter.calls, 1);
  });

  test('surfaces native backend msg for login errors', () async {
    final adapter = _SequenceAdapter([
      _json('{"code":400,"msg":"邮箱或密码错误"}', 400),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);

    await expectLater(
      api.login('user@example.com', 'password123'),
      throwsA(
        isA<GvboardApiException>()
            .having((error) => error.message, 'message', '邮箱或密码错误')
            .having((error) => error.statusCode, 'statusCode', 400),
      ),
    );
    expect(adapter.calls, 1);
  });

  test('preserves validation and rate limit messages from backend', () async {
    final adapter = _SequenceAdapter([
      _json('{"code":422,"msg":"密码必须大于 8 个字符"}', 422),
    ]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);

    await expectLater(
      api.login('user@example.com', '123'),
      throwsA(
        isA<GvboardApiException>()
            .having((error) => error.message, 'message', '密码必须大于 8 个字符')
            .having((error) => error.statusCode, 'statusCode', 422),
      ),
    );

    final limitedAdapter = _SequenceAdapter([
      _json('{"code":429,"msg":"请求过于频繁，请稍后再试"}', 429),
    ]);
    final limitedApi = GvboardApi(
      _config(),
      dio: Dio()..httpClientAdapter = limitedAdapter,
    );
    await expectLater(
      limitedApi.sendEmailCode('user@example.com', 'reset'),
      throwsA(
        isA<GvboardApiException>()
            .having((error) => error.message, 'message', '请求过于频繁，请稍后再试')
            .having((error) => error.statusCode, 'statusCode', 429),
      ),
    );
    expect(limitedAdapter.calls, 1);
  });

  test(
    'compatibly reads legacy error fields and keeps status fallback',
    () async {
      final cases = <(String, int, String)>[
        ('{"error":{"message":"旧错误信息"}}', 400, '旧错误信息'),
        ('{"message":"旧消息字段"}', 401, '旧消息字段'),
        ('{"error":"旧错误字符串"}', 403, '旧错误字符串'),
        ('{"detail":"旧详情字段"}', 422, '旧详情字段'),
        ('{"code":400}', 400, 'GVBoard 请求失败（HTTP 400）'),
      ];
      for (final (body, status, expected) in cases) {
        final adapter = _SequenceAdapter([_json(body, status)]);
        final api = GvboardApi(
          _config(),
          dio: Dio()..httpClientAdapter = adapter,
        );
        await expectLater(
          api.login('user@example.com', 'password123'),
          throwsA(
            isA<GvboardApiException>()
                .having((error) => error.message, 'message', expected)
                .having((error) => error.statusCode, 'statusCode', status),
          ),
        );
      }
    },
  );

  test(
    'accepts non-zero envelope codes on an HTTP 200 error response',
    () async {
      final adapter = _SequenceAdapter([
        _json('{"code":422,"msg":"邮箱格式不正确"}', 200),
      ]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      await expectLater(
        api.login('bad', 'password123'),
        throwsA(
          isA<GvboardApiException>()
              .having((error) => error.message, 'message', '邮箱格式不正确')
              .having((error) => error.statusCode, 'statusCode', 422),
        ),
      );
    },
  );

  test('sends email_code when resetting a password', () async {
    final adapter = _SequenceAdapter([_json('{"data":true}')]);
    final api = GvboardApi(_config(), dio: Dio()..httpClientAdapter = adapter);

    await api.resetPassword(
      email: 'user@example.com',
      password: 'password123',
      code: '123456',
    );

    final request = adapter.requests.single;
    expect(request.uri.path, '/auth/reset-password');
    final data = request.data as Map<String, dynamic>;
    expect(data['email_code'], '123456');
    expect(data['email'], 'user@example.com');
    expect(data['password'], 'password123');
    expect(data.containsKey('code'), isFalse);
  });

  group('工单', () {
    // 不含收尾大括号的字段段，便于与 messages 拼接成详情 JSON。
    const ticketFields =
        '"id":7,"user_id":1,"subject":"无法连接","level":1,"status":0,'
        '"reply_status":0,"subscription_id":null,'
        '"created_at":1700000000,"updated_at":1700000100';
    const ticketJson = '{$ticketFields}';
    const messageJson =
        '{"id":11,"user_id":1,"ticket_id":7,"message":"请帮忙看看",'
        '"created_at":1700000050,"updated_at":1700000050,"is_me":true}';

    test('tickets parses the list', () async {
      final adapter = _SequenceAdapter([_json('{"data":[$ticketJson]}')]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final tickets = await api.tickets();

      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/user/tickets');
      expect(tickets, hasLength(1));
      final ticket = tickets.single;
      expect(ticket.id, 7);
      expect(ticket.subject, '无法连接');
      expect(ticket.level, 1);
      expect(ticket.isOpen, isTrue);
      expect(ticket.replyStatus, 0);
      expect(ticket.messages, isEmpty);
    });

    test('ticket reads detail with messages in order', () async {
      final adapter = _SequenceAdapter([
        _json('{"data":{$ticketFields,"messages":[$messageJson]}}'),
      ]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final detail = await api.ticket(7);

      expect(adapter.requests.single.uri.path, '/user/tickets/7');
      expect(detail.messages, hasLength(1));
      final message = detail.messages.single;
      expect(message.message, '请帮忙看看');
      expect(message.isMe, isTrue);
    });

    test(
      'createTicket posts subject/level/message and omits null subscription',
      () async {
        final adapter = _SequenceAdapter([_json('{"data":$ticketJson}')]);
        final api = GvboardApi(
          _config(),
          dio: Dio()..httpClientAdapter = adapter,
        );

        final created = await api.createTicket(
          subject: '无法连接',
          level: 2,
          message: '请帮忙看看',
        );

        expect(created.id, 7);
        final request = adapter.requests.single;
        expect(request.uri.path, '/user/tickets');
        final data = request.data as Map<String, dynamic>;
        expect(data['subject'], '无法连接');
        expect(data['level'], 2);
        expect(data['message'], '请帮忙看看');
        expect(data.containsKey('subscription_id'), isFalse);
      },
    );

    test('createTicket keeps subscription_id when provided', () async {
      final adapter = _SequenceAdapter([_json('{"data":$ticketJson}')]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      await api.createTicket(
        subject: '无法连接',
        level: 2,
        message: '请帮忙看看',
        subscriptionId: 3,
      );

      final data = adapter.requests.single.data as Map<String, dynamic>;
      expect(data['subscription_id'], 3);
    });

    test('reply posts the message', () async {
      final adapter = _SequenceAdapter([_json('{"data":true}')]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      await api.replyTicket(7, message: '补充：日志在附件');

      final request = adapter.requests.single;
      expect(request.uri.path, '/user/tickets/7/reply');
      final data = request.data as Map<String, dynamic>;
      expect(data['message'], '补充：日志在附件');
    });

    test('close posts without a body', () async {
      final adapter = _SequenceAdapter([_json('{"data":true}')]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      await api.closeTicket(7);

      final request = adapter.requests.single;
      expect(request.uri.path, '/user/tickets/7/close');
      expect(request.data, isNull);
    });

    test('surfaces the unresolved-ticket error for creation', () async {
      final adapter = _SequenceAdapter([
        _json('{"code":400,"msg":"There are other unresolved tickets"}', 400),
      ]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      await expectLater(
        api.createTicket(subject: 'a', level: 1, message: 'b'),
        throwsA(
          isA<GvboardApiException>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having(
                (e) => e.message,
                'message',
                'There are other unresolved tickets',
              ),
        ),
      );
    });
  });

  group('知识库', () {
    test('knowledge parses categories and keeps backend order', () async {
      final adapter = _SequenceAdapter([
        _json(
          '{"data":['
          '{"category":"新手入门","articles":[{"id":1,"category":"新手入门",'
          '"title":"快速上手","updated_at":1700000000}]},'
          '{"category":"客户端","articles":[{"id":2,"category":"客户端",'
          '"title":"Windows 使用教程","updated_at":1700000100},'
          '{"id":3,"category":"客户端","title":"iOS 使用教程",'
          '"updated_at":1700000200}]}'
          ']}',
        ),
      ]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final categories = await api.knowledge();

      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/user/knowledge');
      expect(categories, hasLength(2));
      expect(categories.first.category, '新手入门');
      expect(categories.first.articles.single.title, '快速上手');
      expect(categories.last.articles, hasLength(2));
      expect(categories.last.articles[1].title, 'iOS 使用教程');
    });

    test('knowledgeArticle reads the html body', () async {
      final adapter = _SequenceAdapter([
        _json(
          '{"data":{"id":1,"language":"zh-CN","category":"新手入门",'
          '"title":"快速上手","body":"<h1>步骤</h1><p>下载客户端</p>",'
          '"sort":1,"show":1,"created_at":1700000000,'
          '"updated_at":1700000100}}',
        ),
      ]);
      final api = GvboardApi(
        _config(),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final article = await api.knowledgeArticle(1);

      expect(adapter.requests.single.uri.path, '/user/knowledge/1');
      expect(article.title, '快速上手');
      expect(article.body, '<h1>步骤</h1><p>下载客户端</p>');
      expect(article.updatedAt, 1700000100);
    });
  });
}
