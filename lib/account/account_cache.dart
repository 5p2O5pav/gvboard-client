import 'dart:convert';

import 'package:gvboard/gvboard/gvboard.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 账号页数据快照：邀请概览 + 套餐价 + 保存时间。
///
/// 打开账号页优先展示缓存；缓存超过 [maxAge] 才在后台静默刷新，刷新过程
/// 与失败都对用户不可见。
class AccountPageSnapshot {
  const AccountPageSnapshot({
    required this.overview,
    required this.plans,
    required this.savedAt,
    this.siteUrl = '',
  });

  final GvboardInviteOverview overview;
  final List<Map<String, dynamic>> plans;
  final DateTime savedAt;

  /// 后端管理端"站点网址"（变化频率极低，随快照一起进缓存，
  /// 命中缓存时不再单独请求），用于邀请链接的第二级回退拼接。
  final String siteUrl;

  /// 缓存的有效期：超过后每次显示账号页都尝试静默更新。
  static const maxAge = Duration(hours: 24);

  /// 缓存是否已超过有效期，需要静默更新。
  bool isStale({DateTime? now}) =>
      (now ?? DateTime.now()).difference(savedAt) >= maxAge;

  Map<String, dynamic> toJson() => {
    'overview': overview.toJson(),
    'plans': plans,
    'saved_at': savedAt.millisecondsSinceEpoch,
    'site_url': siteUrl,
  };

  /// 解析失败返回 null，调用方当作无缓存处理。
  static AccountPageSnapshot? fromJson(Map<String, dynamic> json) {
    try {
      final overview = json['overview'];
      final plans = json['plans'];
      final savedAt = json['saved_at'];
      if (overview is! Map || plans is! List || savedAt is! num) return null;
      return AccountPageSnapshot(
        overview: GvboardInviteOverview.fromJson(
          overview.cast<String, dynamic>(),
        ),
        plans: [
          for (final plan in plans)
            if (plan is Map<String, dynamic>) plan,
        ],
        savedAt: DateTime.fromMillisecondsSinceEpoch(savedAt.toInt()),
        siteUrl: json['site_url'] is String ? json['site_url'] as String : '',
      );
    } on Object {
      return null;
    }
  }
}

/// 账号页缓存的读写。按面板 ID（ossId）分 key，避免多线路之间串数据。
class AccountPageCache {
  const AccountPageCache._();

  static String keyOf(String ossId) => 'gvboard.account_page.$ossId';

  /// 读取缓存；无缓存或数据损坏时返回 null。
  static Future<AccountPageSnapshot?> load(String ossId) async {
    if (ossId.isEmpty) return null;
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(keyOf(ossId));
      if (raw == null || raw.isEmpty) return null;
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return AccountPageSnapshot.fromJson(json.cast<String, dynamic>());
    } on Object {
      return null;
    }
  }

  /// 保存快照；存储失败时静默忽略——缓存只是加速，不应打断业务。
  static Future<void> save(String ossId, AccountPageSnapshot snapshot) async {
    if (ossId.isEmpty) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(keyOf(ossId), jsonEncode(snapshot.toJson()));
    } on Object {
      // 存储失败时保持界面上的最新数据不变。
    }
  }
}
