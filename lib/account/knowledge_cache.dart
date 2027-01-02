import 'dart:convert';

import 'package:gvboard/gvboard/gvboard.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 知识库列表快照：分类 + 保存时间。
///
/// 知识库很少更新：打开教程页优先展示缓存，超过 [maxAge] 才在后台静默
/// 刷新，刷新过程与失败都对用户不可见。
class KnowledgeListSnapshot {
  const KnowledgeListSnapshot({
    required this.categories,
    required this.savedAt,
  });

  final List<GvboardKnowledgeCategory> categories;
  final DateTime savedAt;

  /// 缓存的有效期：超过后打开教程页都尝试静默更新。
  static const maxAge = Duration(hours: 24);

  bool isStale({DateTime? now}) =>
      (now ?? DateTime.now()).difference(savedAt) >= maxAge;

  Map<String, dynamic> toJson() => {
    'categories': [for (final category in categories) category.toJson()],
    'saved_at': savedAt.millisecondsSinceEpoch,
  };

  /// 解析失败返回 null，调用方当作无缓存处理。
  static KnowledgeListSnapshot? fromJson(Map<String, dynamic> json) {
    try {
      final categories = json['categories'];
      final savedAt = json['saved_at'];
      if (categories is! List || savedAt is! num) return null;
      return KnowledgeListSnapshot(
        categories: [
          for (final item in categories)
            if (item is Map<String, dynamic>)
              GvboardKnowledgeCategory.fromJson(item),
        ],
        savedAt: DateTime.fromMillisecondsSinceEpoch(savedAt.toInt()),
      );
    } on Object {
      return null;
    }
  }
}

/// 知识库文章快照：正文 + 保存时间。
class KnowledgeArticleSnapshot {
  const KnowledgeArticleSnapshot({
    required this.article,
    required this.savedAt,
  });

  final GvboardKnowledgeArticle article;
  final DateTime savedAt;

  static const maxAge = Duration(hours: 24);

  bool isStale({DateTime? now}) =>
      (now ?? DateTime.now()).difference(savedAt) >= maxAge;

  Map<String, dynamic> toJson() => {
    'article': article.toJson(),
    'saved_at': savedAt.millisecondsSinceEpoch,
  };

  static KnowledgeArticleSnapshot? fromJson(Map<String, dynamic> json) {
    try {
      final article = json['article'];
      final savedAt = json['saved_at'];
      if (article is! Map || savedAt is! num) return null;
      return KnowledgeArticleSnapshot(
        article: GvboardKnowledgeArticle.fromJson(
          article.cast<String, dynamic>(),
        ),
        savedAt: DateTime.fromMillisecondsSinceEpoch(savedAt.toInt()),
      );
    } on Object {
      return null;
    }
  }
}

/// 知识库缓存的读写。按面板 ID（ossId）分 key，文章再按文章 ID 分 key，
/// 避免多线路之间串数据。
class KnowledgeCache {
  const KnowledgeCache._();

  static String _listKeyOf(String ossId) => 'gvboard.knowledge.$ossId';

  static String _articleKeyOf(String ossId, int id) =>
      'gvboard.knowledge.article.$ossId.$id';

  /// 读取列表缓存；无缓存或数据损坏时返回 null。
  static Future<KnowledgeListSnapshot?> loadList(String ossId) async {
    if (ossId.isEmpty) return null;
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_listKeyOf(ossId));
      if (raw == null || raw.isEmpty) return null;
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return KnowledgeListSnapshot.fromJson(json.cast<String, dynamic>());
    } on Object {
      return null;
    }
  }

  /// 保存列表缓存；存储失败时静默忽略——缓存只是加速，不应打断业务。
  static Future<void> saveList(String ossId, KnowledgeListSnapshot snapshot) =>
      _save(_listKeyOf(ossId), snapshot.toJson());

  static Future<KnowledgeArticleSnapshot?> loadArticle(
    String ossId,
    int id,
  ) async {
    if (ossId.isEmpty) return null;
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_articleKeyOf(ossId, id));
      if (raw == null || raw.isEmpty) return null;
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return KnowledgeArticleSnapshot.fromJson(json.cast<String, dynamic>());
    } on Object {
      return null;
    }
  }

  static Future<void> saveArticle(
    String ossId,
    KnowledgeArticleSnapshot snapshot,
  ) => _save(_articleKeyOf(ossId, snapshot.article.id), snapshot.toJson());

  static Future<void> _save(String key, Map<String, dynamic> json) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(key, jsonEncode(json));
    } on Object {
      // 存储失败时保持界面上的最新数据不变。
    }
  }
}
