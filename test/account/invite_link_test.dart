import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/account/account_cache.dart';
import 'package:gvboard/account/invite_link.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';

import '../helpers/preferences.dart';

void main() {
  group('buildInviteLink', () {
    test('模板含 {code} 时替换占位符', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code={code}',
          fallbackSiteUrl: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://www.example.com/#/register?code=mksU915x',
      );
    });

    test('模板不含 {code} 时追加到末尾', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackSiteUrl: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://www.example.com/#/register?code=mksU915x',
      );
    });

    test('模板留空时回退到后端站点网址（与 Web 端拼法一致）', () {
      expect(
        buildInviteLink(
          template: '',
          fallbackSiteUrl: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://panel.example.com/#/register?code=mksU915x',
      );
    });

    test('模板与回退源都为空时返回裸邀请码', () {
      expect(
        buildInviteLink(template: '', fallbackSiteUrl: '', code: 'mksU915x'),
        'mksU915x',
      );
    });

    test('模板留空时回退到后端站点网址', () {
      expect(
        buildInviteLink(
          template: '',
          fallbackSiteUrl: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://panel.example.com/#/register?code=mksU915x',
      );
    });

    test('站点网址末尾多余斜杠会被规整', () {
      expect(
        buildInviteLink(
          template: '',
          fallbackSiteUrl: 'https://panel.example.com///',
          code: 'mksU915x',
        ),
        'https://panel.example.com/#/register?code=mksU915x',
      );
    });

    test('邀请码会做 URL 编码', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackSiteUrl: '',
          code: 'a/b c',
        ),
        'https://www.example.com/#/register?code=a%2Fb%20c',
      );
    });

    test('空邀请码返回空串', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackSiteUrl: 'https://panel.example.com',
          code: '  ',
        ),
        '',
      );
    });
  });

  group('commissionTickerMessages', () {
    const plans = [
      {'month_price': 1000, 'quarter_price': 3000, 'year_price': 30000},
      {'month_price': 2000},
    ];

    test('佣金比例为 0 或没有套餐价时不播报', () {
      expect(
        commissionTickerMessages(plans: plans, commissionRate: 0, seed: 1),
        isEmpty,
      );
      expect(
        commissionTickerMessages(plans: const [], commissionRate: 30, seed: 1),
        isEmpty,
      );
    });

    test('金额都来自套餐价 × 佣金比例，不凭空生成', () {
      final messages = commissionTickerMessages(
        plans: plans,
        commissionRate: 30,
        seed: 7,
        count: 60,
      );
      expect(messages, hasLength(60));
      const allowed = {'3.00', '6.00', '9.00', '90.00'};
      for (final message in messages.where(
        (message) => message.contains('获得了'),
      )) {
        final match = RegExp(r'¥([\d.]+) 佣金').firstMatch(message);
        expect(match, isNotNull, reason: message);
        expect(allowed.contains(match!.group(1)), isTrue, reason: message);
      }
    });

    test('小额佣金出现得更频繁', () {
      var small = 0;
      var large = 0;
      for (var seed = 1; seed <= 30; seed++) {
        for (final message in commissionTickerMessages(
          plans: plans,
          commissionRate: 30,
          seed: seed,
          count: 20,
        )) {
          if (message.contains('¥3.00') || message.contains('¥6.00')) {
            small++;
          }
          if (message.contains('¥90.00')) large++;
        }
      }
      expect(small, greaterThan(large * 3));
    });

    test('同一 seed 结果稳定，不做随机播放', () {
      final first = commissionTickerMessages(
        plans: plans,
        commissionRate: 30,
        seed: 42,
        count: 12,
      );
      final second = commissionTickerMessages(
        plans: plans,
        commissionRate: 30,
        seed: 42,
        count: 12,
      );
      expect(first, second);
    });

    test('邮箱保持打码格式，不可反推真实账号', () {
      final messages = commissionTickerMessages(
        plans: plans,
        commissionRate: 30,
        seed: 3,
        count: 40,
      );
      final emailPattern = RegExp(
        r'^(1\d{2}\*{4}\d{4}|[a-z0-9]{2,3}\*\*\*[a-z0-9]{2,4})'
        r'@(qq|163|gmail|outlook|126|foxmail)\.com 获得了',
      );
      for (final message in messages) {
        expect(emailPattern.hasMatch(message), isTrue, reason: message);
      }
    });
  });

  group('OSS invite_url', () {
    Map<String, dynamic> configJson([String? inviteUrl]) => {
      'oss_id': 'test',
      'brand': {'name': 'A'},
      'website_url': 'https://www.example.com',
      'apis': [
        {'id': 'a', 'base_url': 'https://api.example.com'},
      ],
      'invite_url': ?inviteUrl,
    };

    test('解析与校验通过，含 {code} 占位符', () {
      final config = OssConfig.fromJson(
        configJson('https://www.example.com/#/register?code={code}'),
      );
      expect(
        config.inviteUrl,
        'https://www.example.com/#/register?code={code}',
      );
      config.validate(requireApi: true);
    });

    test('校验通过，纯前缀模板', () {
      final config = OssConfig.fromJson(
        configJson('https://www.example.com/#/register?code='),
      );
      expect(config.inviteUrl, 'https://www.example.com/#/register?code=');
      config.validate(requireApi: true);
    });

    test('非法模板被拒绝', () {
      final config = OssConfig.fromJson(configJson('javascript:alert(1)'));
      expect(
        () => config.validate(requireApi: true),
        throwsA(isA<FormatException>()),
      );
    });

    test('字段缺省时不影响旧配置', () {
      final config = OssConfig.fromJson(configJson());
      expect(config.inviteUrl, '');
      config.validate(requireApi: true);
    });
  });

  test('inviteShareText 包含应用名与链接', () {
    final text = inviteShareText(
      appName: 'GVBoard',
      link: 'https://www.example.com/#/register?code=mksU915x',
    );
    expect(text, contains('GVBoard'));
    expect(text, contains('https://www.example.com/#/register?code=mksU915x'));
  });

  group('OSS invite_commission_loop', () {
    Map<String, dynamic> configJson([Object? loop]) => {
      'oss_id': 'test',
      'brand': {'name': 'A'},
      'website_url': 'https://www.example.com',
      'apis': [
        {'id': 'a', 'base_url': 'https://api.example.com'},
      ],
      'invite_commission_loop': ?loop,
    };

    test('true 表示循环返佣', () {
      expect(OssConfig.fromJson(configJson(true)).inviteCommissionLoop, isTrue);
    });

    test('false 表示首单返佣', () {
      expect(
        OssConfig.fromJson(configJson(false)).inviteCommissionLoop,
        isFalse,
      );
    });

    test('缺省为 null，走默认文案', () {
      final config = OssConfig.fromJson(configJson());
      expect(config.inviteCommissionLoop, isNull);
      config.validate(requireApi: true);
    });
  });

  group('账号页缓存', () {
    AccountPageSnapshot snapshot({DateTime? savedAt}) => AccountPageSnapshot(
      overview: GvboardInviteOverview.fromJson(const {
        'codes': [
          {'code': 'DEMO1234', 'pv': 5},
        ],
        'stat': {
          'invitees': 3,
          'total_commission': 1234,
          'pending_commission': 120,
          'commission_rate': 30,
          'commission_balance': 800,
        },
      }),
      plans: const [
        {'id': 1, 'name': '体验套餐', 'month_price': 1250},
      ],
      savedAt: savedAt ?? DateTime(2026, 12, 31, 12),
      siteUrl: 'https://site.example.com',
    );

    test('快照序列化后可完整还原', () {
      final restored = AccountPageSnapshot.fromJson(snapshot().toJson());
      expect(restored, isNotNull);
      expect(restored!.overview.toJson(), snapshot().overview.toJson());
      expect(restored.plans, snapshot().plans);
      expect(restored.savedAt, snapshot().savedAt);
      expect(restored.siteUrl, 'https://site.example.com');
    });

    test('损坏的缓存解析为 null，按无缓存处理', () {
      expect(AccountPageSnapshot.fromJson(const {}), isNull);
      expect(AccountPageSnapshot.fromJson({'plans': 'bad'}), isNull);
    });

    test('24 小时内不算过期，超过即过期', () {
      final saved = snapshot().savedAt;
      final fresh = snapshot(savedAt: saved);
      expect(fresh.isStale(now: saved.add(const Duration(hours: 23))), isFalse);
      expect(fresh.isStale(now: saved.add(const Duration(hours: 24))), isTrue);
    });

    test('按面板 ID 读写缓存', () async {
      await mockPreferences();
      await AccountPageCache.save('panel-a', snapshot());
      expect(await AccountPageCache.load('panel-a'), isNotNull);
      expect(await AccountPageCache.load('panel-b'), isNull);
      final loaded = await AccountPageCache.load('panel-a');
      expect(loaded!.overview.toJson(), snapshot().overview.toJson());
      expect(loaded.plans.first['name'], '体验套餐');
    });

    test('空面板 ID 不读写', () async {
      await mockPreferences();
      await AccountPageCache.save('', snapshot());
      expect(await AccountPageCache.load(''), isNull);
    });
  });
}
