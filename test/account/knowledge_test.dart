import 'dart:async';

import 'package:gvboard/account/knowledge_cache.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:gvboard/views/account_knowledge.dart';
import 'package:gvboard/widgets/html_description.dart';
import 'package:flutter/widgets.dart' show Widget, SingleChildScrollView;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preferences.dart';
import '../helpers/test_app.dart';

class _Api extends Mock implements GvboardApi {}

const _ossConfig = OssConfig(
  schemaVersion: 1,
  ossId: 'demo',
  brand: OssBrand(name: 'GVBoard'),
  apis: [OssApiEndpoint(id: 'main', baseUrl: 'https://demo.example.com')],
  customerService: OssCustomerService(type: 'web', url: ''),
  offline: OssOfflinePolicy(enabled: false, maxDays: 7),
  clientUpdate: OssClientUpdate(
    latestVersion: '1.0.0',
    minimumVersion: '1.0.0',
    updateUrl: '',
    releaseNotes: '',
  ),
  network: OssNetworkPolicy(apiTimeoutSeconds: 5, apiRetryCount: 0),
);

GvboardKnowledgeCategory _category() => const GvboardKnowledgeCategory(
  category: '新手入门',
  articles: [
    GvboardKnowledgeArticleSummary(
      id: 1,
      category: '新手入门',
      title: '快速上手',
      updatedAt: 1700000000,
    ),
    GvboardKnowledgeArticleSummary(
      id: 2,
      category: '新手入门',
      title: '导入订阅',
      updatedAt: 1700000100,
    ),
  ],
);

GvboardKnowledgeArticle _article() => const GvboardKnowledgeArticle(
  id: 1,
  category: '新手入门',
  title: '快速上手',
  body: '<h1>步骤</h1><p>下载客户端并导入订阅</p>',
  updatedAt: 1700000000,
);

void main() {
  group('知识库缓存', () {
    test('列表缓存往返一致', () async {
      await mockPreferences();
      final savedAt = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final snapshot = KnowledgeListSnapshot(
        categories: [_category()],
        savedAt: savedAt,
      );
      await KnowledgeCache.saveList('demo', snapshot);
      final loaded = await KnowledgeCache.loadList('demo');
      expect(loaded, isNotNull);
      expect(loaded!.categories.single.category, '新手入门');
      expect(loaded.categories.single.articles, hasLength(2));
      expect(loaded.savedAt, savedAt);
    });

    test('缓存损坏返回 null', () async {
      await mockPreferences();
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('gvboard.knowledge.demo', '{broken');
      expect(await KnowledgeCache.loadList('demo'), isNull);
      await preferences.setString(
        'gvboard.knowledge.article.demo.1',
        '{broken',
      );
      expect(await KnowledgeCache.loadArticle('demo', 1), isNull);
    });

    test('超过 24 小时判定为过期', () async {
      await mockPreferences();
      final stale = KnowledgeListSnapshot(
        categories: [_category()],
        savedAt: DateTime.now().subtract(const Duration(hours: 25)),
      );
      expect(stale.isStale(), isTrue);
      // 刚保存的不算过期。
      final fresh = KnowledgeListSnapshot(
        categories: [_category()],
        savedAt: DateTime.now(),
      );
      expect(fresh.isStale(), isFalse);
      final article = KnowledgeArticleSnapshot(
        article: _article(),
        savedAt: DateTime.now().subtract(const Duration(hours: 25)),
      );
      expect(article.isStale(), isTrue);
    });

    test('正文缓存按文章隔离', () async {
      await mockPreferences();
      await KnowledgeCache.saveArticle(
        'demo',
        KnowledgeArticleSnapshot(article: _article(), savedAt: DateTime.now()),
      );
      final loaded = await KnowledgeCache.loadArticle('demo', 1);
      expect(loaded!.article.body, contains('导入订阅'));
      // 其他文章没有缓存。
      expect(await KnowledgeCache.loadArticle('demo', 2), isNull);
      // 其他面板也没有缓存。
      expect(await KnowledgeCache.loadArticle('other', 1), isNull);
    });
  });

  group('教程页', () {
    testWidgets('无缓存时可见拉取并按分类渲染', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.knowledge).thenAnswer((_) async => [_category()]);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgePage(api: api),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('新手入门'), findsOneWidget);
      expect(find.text('快速上手'), findsOneWidget);
      expect(find.text('导入订阅'), findsOneWidget);
    });

    testWidgets('离线时用缓存渲染列表，不报错误', (tester) async {
      await mockPreferences();
      await KnowledgeCache.saveList(
        'demo',
        KnowledgeListSnapshot(
          categories: [_category()],
          savedAt: DateTime.now(),
        ),
      );
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(
        api.knowledge,
      ).thenThrow(const GvboardApiException('网络异常', statusCode: 503));
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgePage(api: api),
        ),
      );
      await tester.pumpAndSettle();
      // 静默刷新失败零提示：缓存内容照常展示。
      expect(find.text('新手入门'), findsOneWidget);
      expect(find.text('快速上手'), findsOneWidget);
      expect(find.text('教程加载失败'), findsNothing);
    });

    testWidgets('无缓存且拉取失败给错误态和重试', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(
        api.knowledge,
      ).thenThrow(const GvboardApiException('网络异常', statusCode: 503));
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgePage(api: api),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('教程加载失败'), findsOneWidget);
      // 重试成功后内容出现。
      when(api.knowledge).thenAnswer((_) async => [_category()]);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('快速上手'), findsOneWidget);
    });

    testWidgets('正文优先渲染缓存，缓存新鲜时不重新拉取', (tester) async {
      await mockPreferences();
      await KnowledgeCache.saveArticle(
        'demo',
        KnowledgeArticleSnapshot(article: _article(), savedAt: DateTime.now()),
      );
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgeArticlePage(
            api: api,
            articleId: 1,
            title: '快速上手',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('下载客户端', findRichText: true), findsOneWidget);
      verifyNever(() => api.knowledgeArticle(any()));
    });

    testWidgets('正文缓存超期时先展示缓存再静默刷新', (tester) async {
      await mockPreferences();
      await KnowledgeCache.saveArticle(
        'demo',
        KnowledgeArticleSnapshot(
          article: _article(),
          savedAt: DateTime.now().subtract(const Duration(hours: 25)),
        ),
      );
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      // 用闸门把静默刷新拦在半途，验证缓存先上屏。
      final gate = Completer<GvboardKnowledgeArticle>();
      when(() => api.knowledgeArticle(1)).thenAnswer((_) => gate.future);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgeArticlePage(
            api: api,
            articleId: 1,
            title: '快速上手',
          ),
        ),
      );
      // 缓存读取完成一帧后，缓存正文立即可见。
      await tester.pump();
      expect(find.textContaining('下载客户端', findRichText: true), findsOneWidget);
      // 静默刷新完成后正文换成新内容。
      gate.complete(
        const GvboardKnowledgeArticle(
          id: 1,
          category: '新手入门',
          title: '快速上手',
          body: '<p>更新后的步骤说明</p>',
          updatedAt: 1700001000,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('更新后的步骤说明', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('正文无缓存时可见拉取，失败给错误态', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(
        () => api.knowledgeArticle(1),
      ).thenThrow(const GvboardApiException('网络异常', statusCode: 503));
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          child: AccountKnowledgeArticlePage(
            api: api,
            articleId: 1,
            title: '快速上手',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('教程加载失败'), findsOneWidget);
      when(() => api.knowledgeArticle(1)).thenAnswer((_) async => _article());
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.textContaining('下载客户端', findRichText: true), findsOneWidget);
    });
  });

  group('HTML 正文渲染', () {
    Widget pumpHtml(String source, {bool markdown = false}) => TestApp(
      wrapInProviderScope: true,
      child: SingleChildScrollView(
        child: HtmlDescription(source, markdown: markdown),
      ),
    );

    testWidgets('渲染标题、段落与有序列表', (tester) async {
      await tester.pumpWidget(
        pumpHtml(
          '<h1>步骤</h1><p>下载客户端</p>'
          '<ol><li>打开设置</li><li>导入订阅</li></ol>',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('步骤', findRichText: true), findsOneWidget);
      expect(find.textContaining('下载客户端', findRichText: true), findsOneWidget);
      expect(find.textContaining('打开设置', findRichText: true), findsOneWidget);
      expect(find.textContaining('导入订阅', findRichText: true), findsOneWidget);
    });

    testWidgets('渲染无订阅锁定段落为弱化提示', (tester) async {
      await tester.pumpWidget(
        pumpHtml('<p>前言</p><div class="content-locked">需要有效订阅才能查看完整内容</div>'),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('需要有效订阅才能查看完整内容', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('忽略脚本标签并保留普通文本', (tester) async {
      await tester.pumpWidget(pumpHtml('<p>正常内容</p><script>alert(1)</script>'));
      await tester.pumpAndSettle();
      expect(find.textContaining('正常内容', findRichText: true), findsOneWidget);
      expect(find.textContaining('alert(1)', findRichText: true), findsNothing);
    });

    testWidgets('Markdown：标题与无序列表按语法渲染', (tester) async {
      await tester.pumpWidget(
        pumpHtml(
          '## 关于佣金\n'
          '1．新用户通过您的“邀请链接”注册\n'
          '2．佣金自动划转至账户余额\n'
          '* 客户端点击“个人中心”进入\n',
          markdown: true,
        ),
      );
      await tester.pumpAndSettle();
      // 全角"1．"不是列表语法：按普通文本行保留（与管理端 breaks 行为一致）。
      expect(
        find.textContaining('新用户通过您的“邀请链接”注册', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('佣金自动划转至账户余额', findRichText: true),
        findsOneWidget,
      );
      // '*' 是真语法：成为列表项后原文星号消失。
      expect(find.textContaining('个人中心', findRichText: true), findsOneWidget);
      expect(find.textContaining('* 客户端点击', findRichText: true), findsNothing);
      // '##' 不会出现在正文里（已转成标题样式）。
      expect(find.textContaining('## 关于佣金', findRichText: true), findsNothing);
    });

    testWidgets('Markdown：单个换行渲染成换行（breaks 语义）', (tester) async {
      await tester.pumpWidget(
        pumpHtml('第一行说明\n第二行说明\n\n第三行说明', markdown: true),
      );
      await tester.pumpAndSettle();
      // breaks：同一段落里的每个换行都独立成行。
      expect(find.textContaining('第一行说明', findRichText: true), findsOneWidget);
      expect(find.textContaining('第二行说明', findRichText: true), findsOneWidget);
      expect(find.textContaining('第三行说明', findRichText: true), findsOneWidget);
    });

    testWidgets('Markdown：以 HTML 块开头的内容按原样渲染', (tester) async {
      await tester.pumpWidget(
        pumpHtml('<p>整段 HTML 内容</p>\n<p>第二段</p>', markdown: true),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('整段 HTML 内容', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('第二段', findRichText: true), findsOneWidget);
    });

    testWidgets('Markdown：围栏代码块不被 breaks 注入破坏', (tester) async {
      await tester.pumpWidget(
        pumpHtml(
          '说明文字\n```\nport: 7890\nmode: rule\n```\n后续说明',
          markdown: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('port: 7890', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('mode: rule', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('说明文字', findRichText: true), findsOneWidget);
      expect(find.textContaining('后续说明', findRichText: true), findsOneWidget);
    });

    testWidgets('Markdown：链接渲染为可点样式文本', (tester) async {
      await tester.pumpWidget(
        pumpHtml('前往 [官网](https://example.com) 下载', markdown: true),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('官网', findRichText: true), findsOneWidget);
      expect(find.textContaining('前往 ', findRichText: true), findsOneWidget);
      expect(find.textContaining('下载', findRichText: true), findsOneWidget);
    });
  });
}
