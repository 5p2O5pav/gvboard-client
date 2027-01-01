import 'dart:math';

/// 邀请链接与佣金播报的纯逻辑，供账号页与测试共用。

/// 把邀请码拼进链接模板：
///
/// - 模板包含 `{code}` 时替换占位符；
/// - 模板不含 `{code}` 时把（编码后的）邀请码追加到模板末尾；
/// - 模板为空时回退到打包时 branding.yaml 填写的 `website_url`
///   （[fallbackSiteUrl]）+ `/#/register?code=` 的注册页，保留
///   website_url 自带的路径，子目录部署的 Web 端同样命中；
/// - website_url 也未填写时返回裸邀请码。
String buildInviteLink({
  required String template,
  required String fallbackSiteUrl,
  required String code,
}) {
  final cleaned = code.trim();
  if (cleaned.isEmpty) return '';
  final encoded = Uri.encodeComponent(cleaned);
  final trimmed = template.trim();
  if (trimmed.isNotEmpty) {
    return trimmed.contains('{code}')
        ? trimmed.replaceAll('{code}', encoded)
        : '$trimmed$encoded';
  }
  // 尾斜杠归一化：无论 website_url 是否带路径、是否以 / 结尾，都拼出
  // 单斜杠的 `/#/register?code=`。
  final siteUrl = fallbackSiteUrl.trim();
  if (siteUrl.isEmpty) return cleaned;
  final prefix = siteUrl.endsWith('/')
      ? siteUrl.substring(0, siteUrl.length - 1)
      : siteUrl;
  return '$prefix/#/register?code=$encoded';
}

/// 分享话术：复制后可直接发给好友。
String inviteShareText({required String appName, required String link}) =>
    '我在用 $appName，稳定又好用！注册就送福利，用我的邀请链接注册：$link';

const _tickerPeriodWeights = {
  'month_price': 8,
  'quarter_price': 4,
  'half_year_price': 3,
  'year_price': 2,
  'two_year_price': 1,
  'three_year_price': 1,
  'onetime_price': 1,
};

const _tickerDomains = [
  'qq.com',
  '163.com',
  'gmail.com',
  'outlook.com',
  '126.com',
  'foxmail.com',
];

const _tickerChars = 'abcdefghjkmnpqrstuvwxyz23456789';

/// 佣金播报文案。
///
/// - 金额一律取自真实套餐价 × 佣金比例（单位分），不凭空生成不存在的数字；
/// - 权重让小额（月付）更常见、大额（年付）更稀有，符合真实成交分布；
/// - 播放顺序由 [seed]（通常传当天日期）驱动：同一天内循环稳定，不做随机
///   打乱，避免同屏跳变；
/// - 佣金比例为 0 或没有任何可用套餐价时返回空列表（不播报）。
List<String> commissionTickerMessages({
  required List<Map<String, dynamic>> plans,
  required int commissionRate,
  required int seed,
  int count = 12,
}) {
  if (commissionRate <= 0) return const [];
  final rewards = <({int cents, int weight})>[];
  for (final entry in _tickerPeriodWeights.entries) {
    for (final plan in plans) {
      final price = plan[entry.key];
      if (price is num && price > 0) {
        rewards.add((
          cents: (price * commissionRate / 100).round(),
          weight: entry.value,
        ));
      }
    }
  }
  if (rewards.isEmpty) return const [];

  final random = Random(seed);
  final totalWeight = rewards.fold(0, (sum, reward) => sum + reward.weight);
  final messages = <String>[];
  for (var i = 0; i < count; i++) {
    var pick = random.nextInt(totalWeight);
    var chosen = rewards.last;
    for (final reward in rewards) {
      if (pick < reward.weight) {
        chosen = reward;
        break;
      }
      pick -= reward.weight;
    }
    messages.add(
      '${maskedEmail(random)} '
      '获得了 ¥${(chosen.cents / 100).toStringAsFixed(2)} 佣金',
    );
  }
  return messages;
}

/// 打码邮箱：保留首尾少量字符，中间用 `***` 或 `****` 遮住，绝不可反推出
/// 真实账号。
String maskedEmail(Random random) {
  final domain = _tickerDomains[random.nextInt(_tickerDomains.length)];
  if (random.nextInt(4) == 0) {
    // 手机号样式的本地部分，例如 138****5678@163.com。
    String digits(int n) =>
        List.filled(n, 0).map((_) => random.nextInt(10)).join();
    return '1${digits(2)}****${digits(4)}@$domain';
  }
  String chars(int n) => List.filled(
    n,
    0,
  ).map((_) => _tickerChars[random.nextInt(_tickerChars.length)]).join();
  return '${chars(2 + random.nextInt(2))}***${chars(2 + random.nextInt(3))}@$domain';
}
