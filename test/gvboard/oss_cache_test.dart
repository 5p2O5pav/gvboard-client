import 'dart:convert';

import 'package:gvboard/oss/oss.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final legacyConfig = {
    'schema_version': 1,
    'oss_id': 'primary',
    'brand': {'name': 'Example'},
    'apis': [
      {'id': 'primary', 'base_url': 'https://api.example.com'},
    ],
    'offline': {'enabled': true, 'max_days': 7},
    'cache_ttl_seconds': 60,
  };

  test(
    'old cached configuration remains available regardless of age',
    () async {
      SharedPreferences.setMockInitialValues({
        'gvboard.oss.config.primary': jsonEncode(legacyConfig),
        'gvboard.oss.cached_at.primary': 1,
      });
      final repository = OssRepository();
      final configs = await repository.loadCached();

      expect(configs.single.ossId, 'primary');
      expect(configs.single.offline.maxDays, 7);
      expect(
        jsonDecode(repository.encode(configs.single)),
        isNot(contains('cache_ttl_seconds')),
      );
    },
  );

  test(
    'legacy TTL is ignored and cache without a timestamp is readable',
    () async {
      SharedPreferences.setMockInitialValues({
        'gvboard.oss.config.primary': jsonEncode({
          ...legacyConfig,
          'cache_ttl_seconds': 'obsolete value',
        }),
      });

      final configs = await OssRepository().loadCached();
      expect(configs.single.apis.single.baseUrl, 'https://api.example.com');
    },
  );
  test(
    'bundled fallback cache entries are ignored and never preferred',
    () async {
      final fallback = {
        ...legacyConfig,
        'oss_id': 'com.follow.gvboard.fallback',
      };
      SharedPreferences.setMockInitialValues({
        'gvboard.oss.config.primary': jsonEncode(legacyConfig),
        'gvboard.oss.cached_at.primary': 1,
        'gvboard.oss.config.com.follow.gvboard.fallback': jsonEncode(fallback),
        'gvboard.oss.cached_at.com.follow.gvboard.fallback': 9999999999999,
      });

      final configs = await OssRepository().loadCached();

      expect(configs.map((config) => config.ossId), ['primary']);
    },
  );

  test('远程配置刷新后清理已下线的旧缓存', () async {
    SharedPreferences.setMockInitialValues({
      'gvboard.oss.config.stale': jsonEncode({...legacyConfig, 'oss_id': 'stale'}),
      'gvboard.oss.cached_at.stale': 1,
    });
    final repository = OssRepository();
    final fresh = OssConfig.fromJson({...legacyConfig, 'oss_id': 'fresh'});

    await repository.saveCached([fresh]);

    final configs = await repository.loadCached();
    expect(configs.map((config) => config.ossId), ['fresh']);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('gvboard.oss.config.stale'), isNull);
    expect(preferences.getInt('gvboard.oss.cached_at.stale'), isNull);
  });

  test('刷新失败或键名含点号的旧缓存按 ossId 精确保留', () async {
    SharedPreferences.setMockInitialValues({
      'gvboard.oss.config.old.id': jsonEncode({...legacyConfig, 'oss_id': 'old.id'}),
      'gvboard.oss.cached_at.old.id': 1,
    });
    final repository = OssRepository();
    final fresh = OssConfig.fromJson({...legacyConfig, 'oss_id': 'old.id'});

    await repository.saveCached([fresh]);

    final configs = await repository.loadCached();
    expect(configs.map((config) => config.ossId), ['old.id']);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('gvboard.oss.config.old.id'), isNotNull);
  });
}
