import 'dart:async' show unawaited;

import 'package:material_ui/material_ui.dart';

import '../account/knowledge_cache.dart';
import '../gvboard/gvboard.dart';
import '../ui/icons/icons.dart';
import '../ui/ui.dart';
import '../widgets/html_description.dart';

/// 教程页：知识库列表，按分类分组。缓存优先：秒开、离线可看；
/// 缓存超过 24 小时且在线时后台静默更新，失败零提示。
class AccountKnowledgePage extends StatefulWidget {
  const AccountKnowledgePage({required this.api, super.key});

  final GvboardApi api;

  @override
  State<AccountKnowledgePage> createState() => _AccountKnowledgePageState();
}

class _AccountKnowledgePageState extends State<AccountKnowledgePage> {
  KnowledgeListSnapshot? _snapshot;

  /// 仅在完全没有缓存时置位：可见的加载态。
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final api = widget.api;
    final cached = await KnowledgeCache.loadList(api.config.ossId);
    if (!mounted) return;
    setState(() => _snapshot = cached);
    if (cached != null && !cached.isStale()) return;
    // 无缓存：可见地拉取一次（失败给出错误态）；有缓存：静默更新。
    final silent = cached != null;
    if (!silent) setState(() => _loading = true);
    try {
      final categories = await api.knowledge();
      final snapshot = KnowledgeListSnapshot(
        categories: categories,
        savedAt: DateTime.now(),
      );
      await KnowledgeCache.saveList(api.config.ossId, snapshot);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      // 有缓存时静默失败保持展示；无缓存才把错误暴露给界面。
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(title: '教程', body: _body(context));
  }

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CommonCircleLoading());
    final snapshot = _snapshot;
    if (snapshot == null) {
      return NullStatus(
        label: '教程加载失败',
        illustration: NullStatusIllustration.error,
        action: TextButton(
          onPressed: () => unawaited(_load()),
          child: const Text('重试'),
        ),
      );
    }
    final categories = snapshot.categories;
    if (categories.isEmpty) {
      return const NullStatus(label: '暂无教程');
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        context.contentTopPadding,
        16,
        16 + context.bottomInset,
      ),
      children: [
        for (final category in categories) ...[
          ListHeader(title: category.category),
          generateSection(
            items: [
              for (final article in category.articles)
                ListItem(
                  title: Text(
                    article.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const GlyphIcon(AppGlyphs.chevronForward),
                  onTap: () => unawaited(_openArticle(article)),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Future<void> _openArticle(GvboardKnowledgeArticleSummary article) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AccountKnowledgeArticlePage(
          api: widget.api,
          articleId: article.id,
          title: article.title,
        ),
      ),
    );
  }
}

/// 教程正文页：正文缓存优先（秒开、离线可读），超过 24 小时且在线时后台
/// 静默更新，失败零提示；完全没有缓存才可见地拉取。
class AccountKnowledgeArticlePage extends StatefulWidget {
  const AccountKnowledgeArticlePage({
    required this.api,
    required this.articleId,
    required this.title,
    super.key,
  });

  final GvboardApi api;
  final int articleId;

  /// 列表带的标题：正文缓存未命中时顶栏先用它。
  final String title;

  @override
  State<AccountKnowledgeArticlePage> createState() =>
      _AccountKnowledgeArticlePageState();
}

class _AccountKnowledgeArticlePageState
    extends State<AccountKnowledgeArticlePage> {
  KnowledgeArticleSnapshot? _snapshot;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final api = widget.api;
    final cached = await KnowledgeCache.loadArticle(
      api.config.ossId,
      widget.articleId,
    );
    if (!mounted) return;
    setState(() => _snapshot = cached);
    if (cached != null && !cached.isStale()) return;
    final silent = cached != null;
    if (!silent) setState(() => _loading = true);
    try {
      final article = await api.knowledgeArticle(widget.articleId);
      final snapshot = KnowledgeArticleSnapshot(
        article: article,
        savedAt: DateTime.now(),
      );
      await KnowledgeCache.saveArticle(api.config.ossId, snapshot);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      // 有缓存时静默失败保持展示；无缓存才把错误暴露给界面。
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final article = _snapshot?.article;
    return CommonScaffold(
      title: article?.title ?? widget.title,
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CommonCircleLoading());
    final article = _snapshot?.article;
    if (article == null) {
      return NullStatus(
        label: '教程加载失败',
        illustration: NullStatusIllustration.error,
        action: TextButton(
          onPressed: () => unawaited(_load()),
          child: const Text('重试'),
        ),
      );
    }
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        context.contentTopPadding,
        16,
        16 + context.bottomInset,
      ),
      child: HtmlDescription(article.body, markdown: true),
    );
  }
}
