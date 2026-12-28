import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/common/auth_activity.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NotFoundLoader {
  final requests = <String>[];

  Future<OssConfig> call(String url) async {
    requests.add(url);
    final options = RequestOptions(path: url);
    throw DioException(
      requestOptions: options,
      response: Response(requestOptions: options, statusCode: 404),
      type: DioExceptionType.badResponse,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'tries bundled remote OSS URLs in order and reports every hop',
    () async {
      final loader = _NotFoundLoader();
      final repository = OssRepository(
        remoteUrls: const [
          'https://oss1.example.com/config.oss',
          'https://oss2.example.com/config.oss',
          'https://oss3.example.com/config.oss',
        ],
        remoteLoader: loader.call,
      );
      final events = <AuthActivity>[];

      final configs = await repository.loadBundledOrCached(
        onActivity: events.add,
      );

      expect(configs, isEmpty);
      expect(loader.requests, [
        'https://oss1.example.com/config.oss',
        'https://oss2.example.com/config.oss',
        'https://oss3.example.com/config.oss',
      ]);
      expect(events.map((event) => event.type), [
        AuthActivityType.ossLocalReading,
        AuthActivityType.ossRemoteAttempt,
        AuthActivityType.ossRemoteFailureRetryNext,
        AuthActivityType.ossRemoteAttempt,
        AuthActivityType.ossRemoteFailureRetryNext,
        AuthActivityType.ossRemoteAttempt,
        AuthActivityType.ossRemoteFailed,
        AuthActivityType.ossSearchingLocal,
        AuthActivityType.ossCheckingBundled,
        AuthActivityType.ossBundledMissing,
        AuthActivityType.ossLocalMissing,
      ]);
      expect(
        events
            .where((event) => event.type == AuthActivityType.ossRemoteAttempt)
            .map((event) => (event.attempt, event.total)),
        [(1, 3), (2, 3), (3, 3)],
      );
      expect(
        events
            .where(
              (event) =>
                  event.type == AuthActivityType.ossRemoteFailureRetryNext,
            )
            .map((event) => event.failure?.statusCode),
        [404, 404],
      );
    },
  );

  test('uses a cached local OSS configuration before remote refresh', () async {
    final config = {
      'schema_version': 1,
      'oss_id': 'cached',
      'brand': {'name': 'Cached'},
      'apis': [
        {'id': 'main', 'base_url': 'https://api.example.com'},
      ],
    };
    SharedPreferences.setMockInitialValues({
      'gvboard.oss.config.cached': jsonEncode(config),
      'gvboard.oss.cached_at.cached': 1,
    });
    final loader = _NotFoundLoader();
    final repository = OssRepository(
      remoteUrls: const ['https://oss.example.com/config.oss'],
      remoteLoader: loader.call,
    );
    final events = <AuthActivity>[];

    final configs = await repository.loadBundledOrCached(
      onActivity: events.add,
    );

    expect(configs.single.ossId, 'cached');
    expect(loader.requests, isEmpty);
    expect(events.map((event) => event.type), [
      AuthActivityType.ossLocalReading,
      AuthActivityType.ossCacheFound,
      AuthActivityType.ossLocalFound,
    ]);
  });
}
