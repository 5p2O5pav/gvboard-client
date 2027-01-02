import 'dart:async' show unawaited;

import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:html/dom.dart' as html;
import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ui/ui.dart';

/// HTML/Markdown 文本块渲染：商店套餐描述与知识库教程共用。
///
/// 与管理端预览（web/shared 的 Markdown.vue，markdown-it）同一套约定：
/// [markdown] 为 true 时按 Markdown 解析——正文以 HTML 块标签开头则按原样
/// 走 HTML 渲染（避免缩进的 HTML 被当成代码块），否则转成 HTML 再渲染，
/// 单个换行按 `breaks` 语义渲染成换行，裸链接自动可点。
///
/// 支持标题、段落、有序/无序列表、加粗/斜体/下划线/删除线、点按外开的链接、
/// 网络图片、分隔线、表格（按行铺平）与等宽代码块；脚本等危险标签直接忽略。
/// `.content-locked` 段落（无订阅时的提示文案）以弱化色展示。
class HtmlDescription extends StatefulWidget {
  const HtmlDescription(this.source, {super.key, this.markdown = false});

  final String source;

  /// Markdown 内容：先转成 HTML 再渲染（与后端用户端一致）。
  final bool markdown;

  @override
  State<HtmlDescription> createState() => _HtmlDescriptionState();
}

/// 与 Markdown.vue 相同的判定：这些块级标签开头的内容当作纯 HTML。
final RegExp _htmlStart = RegExp(
  r'^\s*<(?:!--|!doctype|html|head|body|style|div|section|article|header|'
  r'main|center|table|p|h[1-6]|ul|ol)\b',
  caseSensitive: false,
);

/// 下一行以这些标记开头时，是块边界（列表/标题/引用/围栏/表格行），
/// 当前行的换行由块解析处理，不再注入硬换行。
final RegExp _blockStart = RegExp(
  r'^\s*(?:[-*+]\s|\d{1,9}[.)]\s|#{1,6}\s|>|```|~~~|\|)',
);

/// markdown-it 的 `breaks: true`：段落里的单个换行渲染成 <br>。
/// Dart markdown 没有这个开关，等价做法是给普通行尾注入硬换行（两个空格）；
/// 代码围栏内的行原样保留。
String _applyBreaks(String markdown) {
  final lines = markdown.split('\n');
  var inFence = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fence = line.trimLeft();
    if (inFence) {
      if (fence.startsWith('```') || fence.startsWith('~~~')) {
        inFence = false;
      }
      continue;
    }
    if (fence.startsWith('```') || fence.startsWith('~~~')) {
      inFence = true;
      continue;
    }
    final next = i + 1 < lines.length ? lines[i + 1] : '';
    if (line.trim().isEmpty || next.trim().isEmpty) continue;
    if (_blockStart.hasMatch(next)) continue;
    if (line.endsWith('  ') || line.endsWith('\\')) continue;
    lines[i] = '$line  ';
  }
  return lines.join('\n');
}

String _markdownToHtml(String source) {
  if (_htmlStart.hasMatch(source)) return source;
  return md.markdownToHtml(
    _applyBreaks(source),
    extensionSet: md.ExtensionSet.gitHubFlavored,
  );
}

class _HtmlDescriptionState extends State<HtmlDescription> {
  static const _lineHeight = 20.0;
  static const _explicitLineGap = 5.0;

  /// 每次构建都会新建链接手势识别器，换源或销毁时统一释放。
  final _recognizers = <TapGestureRecognizer>[];

  TapGestureRecognizer _linkRecognizer(String href) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () => unawaited(_openLink(href));
    _recognizers.add(recognizer);
    return recognizer;
  }

  Future<void> _openLink(String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      // 教程里的链接打不开就忽略，不打断阅读。
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void didUpdateWidget(covariant HtmlDescription oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _disposeRecognizers();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  /// 解析成块列表：每块是行内 span 集合（空集合渲染为空行占位）或图片。
  List<Object> _blocks(BuildContext context) {
    final colorScheme = context.colorScheme;
    // A source newline next to <br> is formatting, not another line break.
    var source = widget.source;
    if (widget.markdown) source = _markdownToHtml(source);
    final normalized = source.replaceAll(
      RegExp(r'\s*<br\s*/?>\s*', caseSensitive: false),
      '<br>',
    );
    final blocks = <Object>[];
    var line = <InlineSpan>[];

    void flushLine() {
      blocks.add(line);
      line = <InlineSpan>[];
    }

    void visit(
      Iterable<html.Node> nodes,
      TextStyle? inherited, {
      TapGestureRecognizer? link,
    }) {
      for (final node in nodes) {
        if (node is html.Text) {
          if (node.text.isNotEmpty) {
            line.add(
              TextSpan(text: node.text, style: inherited, recognizer: link),
            );
          }
          continue;
        }
        if (node is! html.Element) continue;
        final tag = node.localName;
        if (const {
          'script',
          'style',
          'iframe',
          'object',
          'template',
          'head',
          'meta',
          'link',
        }.contains(tag)) {
          continue;
        }
        // 无订阅锁定段落：整块以弱化色展示，后端已写入提示文案。
        final classes = node.attributes['class'];
        if (classes != null && classes.contains('content-locked')) {
          final dimmed = (inherited ?? const TextStyle()).copyWith(
            color: colorScheme.onSurface.opacity50,
          );
          visit(node.nodes, dimmed, link: link);
          flushLine();
          continue;
        }
        if (tag == 'br') {
          flushLine();
          continue;
        }
        if (tag == 'hr') {
          // 分隔线渲染为一个空行占位。
          flushLine();
          continue;
        }
        if (tag == 'img') {
          final src = node.attributes['src']?.trim();
          if (src != null && src.isNotEmpty) {
            flushLine();
            blocks.add(_ImageBlock(src));
          }
          continue;
        }
        if (tag == 'ul' || tag == 'ol') {
          // 列表标记由父级统一写入：无序 •、有序 1. 2. 3.。
          var index = 1;
          for (final child in node.nodes) {
            if (child is html.Element && child.localName == 'li') {
              line.add(
                TextSpan(
                  text: tag == 'ol' ? '$index. ' : '• ',
                  style: inherited,
                ),
              );
              visit(child.nodes, inherited, link: link);
              flushLine();
              index++;
            }
          }
          continue;
        }
        if (tag == 'tr') {
          // 表格按行铺平：一行一个表格行，单元格之间留空格。
          visit(node.nodes, inherited, link: link);
          flushLine();
          continue;
        }
        if (tag == 'td' || tag == 'th') {
          visit(node.nodes, inherited, link: link);
          line.add(const TextSpan(text: '　'));
          continue;
        }
        TextStyle? ownStyle;
        TapGestureRecognizer? childLink = link;
        switch (tag) {
          case 'b' || 'strong' || 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
            ownStyle = AppTextStyle.headline
                .of(context)
                .copyWith(height: _lineHeight / AppTextStyle.headline.size);
          case 'em' || 'i':
            ownStyle = const TextStyle(fontStyle: FontStyle.italic);
          case 'u':
            ownStyle = const TextStyle(decoration: TextDecoration.underline);
          case 'del' || 's':
            ownStyle = const TextStyle(decoration: TextDecoration.lineThrough);
          case 'pre' || 'code':
            ownStyle = const TextStyle(fontFamily: 'monospace');
          case 'blockquote':
            ownStyle = TextStyle(
              fontStyle: FontStyle.italic,
              color: colorScheme.onSurface.opacity60,
            );
          case 'a':
            final href = node.attributes['href']?.trim();
            if (href != null && href.isNotEmpty) {
              childLink = _linkRecognizer(href);
              ownStyle = TextStyle(
                color: colorScheme.primary,
                decoration: TextDecoration.underline,
                decorationColor: colorScheme.primary,
              );
            }
        }
        final style = ownStyle == null
            ? inherited
            : inherited?.merge(ownStyle) ?? ownStyle;
        visit(node.nodes, style, link: childLink);
        if (const {
          'p',
          'div',
          'h1',
          'h2',
          'h3',
          'h4',
          'h5',
          'h6',
          'blockquote',
          'pre',
          'table',
        }.contains(tag)) {
          flushLine();
        }
      }
    }

    visit(html.parseFragment(normalized).nodes, null);
    blocks.add(line);
    return blocks;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final style = context.listSubtitleStyle.copyWith(
      height: _lineHeight / AppTextStyle.subheadline.size,
    );
    final blocks = _blocks(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < blocks.length; index++) ...[
          if (index > 0) const SizedBox(height: _explicitLineGap),
          switch (blocks[index]) {
            final _ImageBlock image => Image.network(
              image.url,
              fit: BoxFit.contain,
              width: double.infinity,
              errorBuilder: (_, _, _) => Text(
                '图片加载失败',
                style: style.copyWith(color: colorScheme.onSurface.opacity50),
              ),
            ),
            final List<InlineSpan> spans when spans.isEmpty => const SizedBox(
              height: _lineHeight,
            ),
            final List<InlineSpan> spans => Text.rich(
              TextSpan(children: spans),
              style: style,
            ),
            _ => const SizedBox.shrink(),
          },
        ],
      ],
    );
  }
}

/// 正文里的一张图片，独占一行。
class _ImageBlock {
  const _ImageBlock(this.url);

  final String url;
}
