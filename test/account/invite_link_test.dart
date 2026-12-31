import 'package:flutter_test/flutter_test.dart';
import 'package:gvboard/account/invite_link.dart';
import 'package:gvboard/oss/oss.dart';

void main() {
  group('buildInviteLink', () {
    test('模板含 {code} 时替换占位符', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code={code}',
          fallbackOrigin: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://www.example.com/#/register?code=mksU915x',
      );
    });

    test('模板不含 {code} 时追加到末尾', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackOrigin: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://www.example.com/#/register?code=mksU915x',
      );
    });

    test('模板留空时回退到面板同源注册页', () {
      expect(
        buildInviteLink(
          template: '',
          fallbackOrigin: 'https://panel.example.com',
          code: 'mksU915x',
        ),
        'https://panel.example.com/#/register?code=mksU915x',
      );
    });

    test('模板与回退源都为空时返回裸邀请码', () {
      expect(
        buildInviteLink(template: '', fallbackOrigin: '', code: 'mksU915x'),
        'mksU915x',
      );
    });

    test('邀请码会做 URL 编码', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackOrigin: '',
          code: 'a/b c',
        ),
        'https://www.example.com/#/register?code=a%2Fb%20c',
      );
    });

    test('空邀请码返回空串', () {
      expect(
        buildInviteLink(
          template: 'https://www.example.com/#/register?code=',
          fallbackOrigin: 'https://panel.example.com',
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
      for (final message
          in messages.where((message) => message.contains('刚刚获得'))) {
        final match = RegExp(r'¥([\d.]+) 佣金').firstMatch(message);
        expect(match, isNotNull, reason: message);
        expect(
          allowed.contains(match!.group(1)),
          isTrue,
          reason: message,
        );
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
        r'@(qq|163|gmail|outlook|126|foxmail)\.com 刚刚获得',
      );
      final countPattern = RegExp(r'^今日已有 \d{2,3} 位用户获得佣金$');
      for (final message in messages) {
        expect(
          emailPattern.hasMatch(message) || countPattern.hasMatch(message),
          isTrue,
          reason: message,
        );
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
      expect(config.inviteUrl, 'https://www.example.com/#/register?code={code}');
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
}
