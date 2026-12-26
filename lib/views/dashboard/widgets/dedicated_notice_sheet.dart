import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/providers/providers.dart';
import 'package:gvboard/ui/icons/icons.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<void> showGvboardNotices(BuildContext context) {
  return showSheet<void>(
    context: context,
    builder: (_) => const _NoticeSheet(),
  );
}

class _NoticeSheet extends ConsumerStatefulWidget {
  const _NoticeSheet();

  @override
  ConsumerState<_NoticeSheet> createState() => _NoticeSheetState();
}

class _NoticeSheetState extends ConsumerState<_NoticeSheet> {
  late Future<List<GvboardNotice>> _future;
  int? _selectedId;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<List<GvboardNotice>> _load() async {
    final account = ref.read(accountProvider);
    if (account.state.status != AccountStatus.online || account.api == null) {
      throw const GvboardApiException('离线状态下暂时无法查看公告');
    }
    return account.api!.notices();
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(
      title: '公告',
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: '刷新公告',
          onPressed: _reload,
        ),
      ],
      body: FutureBuilder<List<GvboardNotice>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CommonCircleLoading());
          }
          if (snapshot.hasError) {
            return _NoticeMessage(
              text: '公告加载失败：${snapshot.error}',
              onRetry: _reload,
            );
          }
          final notices = snapshot.data ?? const <GvboardNotice>[];
          if (notices.isEmpty) {
            return const _NoticeMessage(text: '暂无公告');
          }
          var selected = notices.first;
          for (final notice in notices) {
            if (notice.id == _selectedId) {
              selected = notice;
              break;
            }
          }
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding,
              16,
              24 + context.bottomInset,
            ),
            children: [
              if (notices.length > 1) ...[
                SizedBox(
                  height: 76,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: notices.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final notice = notices[index];
                      final active = notice.id == selected.id;
                      final primary = context.colorScheme.primary;
                      return SizedBox(
                        width: 190,
                        child: Material(
                          color: active
                              ? primary.withValues(alpha: 0.08)
                              : context.raisedSurfaceLevel.colorOf(
                                  context.colorScheme,
                                ),
                          shape: AppShape.all(16).copyWith(
                            side: BorderSide(
                              color: active
                                  ? primary.withValues(alpha: 0.55)
                                  : Colors.transparent,
                              width: 1.2,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () =>
                                setState(() => _selectedId = notice.id),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 9),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    notice.title.isEmpty
                                        ? '未命名公告'
                                        : notice.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.subheadline
                                        .of(context, emphasized: true)
                                        .copyWith(
                                          color: active
                                              ? primary
                                              : context.colorScheme.onSurface,
                                        ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    _dateText(notice.createdAt),
                                    maxLines: 1,
                                    style: AppTextStyle.caption1
                                        .of(context)
                                        .copyWith(
                                          color: context
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Container(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                decoration: ShapeDecoration(
                  color: context.raisedSurfaceLevel.colorOf(
                    context.colorScheme,
                  ),
                  shape: AppShape.all(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      selected.title.isEmpty ? '公告' : selected.title,
                      style: AppTextStyle.title2.of(context, emphasized: true),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          _dateText(selected.createdAt),
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                        ),
                        for (final tag in selected.tags)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: ShapeDecoration(
                              color: context.colorScheme.primary.withValues(
                                alpha: 0.1,
                              ),
                              shape: AppShape.full,
                            ),
                            child: Text(
                              tag,
                              style: AppTextStyle.caption1
                                  .of(context, emphasized: true)
                                  .copyWith(color: context.colorScheme.primary),
                            ),
                          ),
                      ],
                    ),
                    if (selected.imgUrl case final url?
                        when url.trim().isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: ShapeDecoration(shape: AppShape.all(14)),
                        child: Image.network(
                          url,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    _NoticeBody(source: selected.content),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _dateText(int seconds) {
    if (seconds <= 0) return '';
    final time = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }
}

class _NoticeMessage extends StatelessWidget {
  const _NoticeMessage({required this.text, this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            if (onRetry != null)
              OutlinedButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

/// A small Markdown renderer for notices: headings, lists, code blocks, bold,
/// italic and inline code, enough for admin-written announcements.
class _NoticeBody extends StatelessWidget {
  const _NoticeBody({required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final color = context.colorScheme.onSurface;
    final base = AppTextStyle.subheadline
        .of(context)
        .copyWith(color: color, height: 1.65);
    final lines = source.replaceAll('\r\n', '\n').split('\n');
    final children = <Widget>[];
    var inCode = false;
    final codeBuffer = <String>[];
    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      if (line.trimLeft().startsWith('```')) {
        if (inCode) {
          children.add(_codeBlock(context, codeBuffer.join('\n')));
          codeBuffer.clear();
          inCode = false;
        } else {
          inCode = true;
        }
        continue;
      }
      if (inCode) {
        codeBuffer.add(rawLine);
        continue;
      }
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        children.add(const SizedBox(height: 8));
        continue;
      }
      final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (heading != null) {
        final level = heading.group(1)!.length;
        final headingStyle =
            (level <= 2
                    ? AppTextStyle.title3.of(context, emphasized: true)
                    : AppTextStyle.headline.of(context, emphasized: true))
                .copyWith(color: color);
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: _inlineText(context, heading.group(2)!, headingStyle),
          ),
        );
        continue;
      }
      final bullet = RegExp(r'^[-*•]\s+(.*)$').firstMatch(trimmed);
      if (bullet != null) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 16,
                  child: Text(
                    '•',
                    style: AppTextStyle.subheadline
                        .of(context, emphasized: true)
                        .copyWith(color: base.color),
                  ),
                ),
                Expanded(child: _inlineText(context, bullet.group(1)!, base)),
              ],
            ),
          ),
        );
        continue;
      }
      final numbered = RegExp(r'^(\d+)[.)]\s+(.*)$').firstMatch(trimmed);
      if (numbered != null) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: Text(
                    '${numbered.group(1)}.',
                    style: AppTextStyle.subheadline
                        .of(context, emphasized: true)
                        .copyWith(color: base.color),
                  ),
                ),
                Expanded(child: _inlineText(context, numbered.group(2)!, base)),
              ],
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('>')) {
        children.add(
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: ShapeDecoration(
              color: context.colorScheme.primary.withValues(alpha: 0.06),
              shape: AppShape.all(10),
            ),
            child: _inlineText(
              context,
              trimmed.replaceFirst(RegExp(r'^>\s?'), ''),
              base.copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ),
        );
        continue;
      }
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _inlineText(context, trimmed, base),
        ),
      );
    }
    if (inCode && codeBuffer.isNotEmpty) {
      children.add(_codeBlock(context, codeBuffer.join('\n')));
    }
    if (children.isEmpty) {
      children.add(Text(source, style: base));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _codeBlock(BuildContext context, String code) => Container(
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(12),
    decoration: ShapeDecoration(
      color: context.colorScheme.surfaceContainerHighest.withValues(
        alpha: 0.55,
      ),
      shape: AppShape.all(12),
    ),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Text(
        code,
        style: dashboardTextStyle(
          context,
          fontFamily: 'monospace',
          size: 12,
          height: 1.5,
          color: context.colorScheme.onSurface,
        ),
      ),
    ),
  );

  Widget _inlineText(BuildContext context, String text, TextStyle style) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(
      r'(\*\*[^*]+\*\*|__[^_]+__|`[^`]+`|\*[^*]+\*|\[[^\]]+\]\([^)]+\))',
    );
    var cursor = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('**') || token.startsWith('__')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: dashboardSpanStyle(weight: FontWeight.w800),
          ),
        );
      } else if (token.startsWith('`')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: dashboardSpanStyle(
              fontFamily: 'monospace',
              size: style.fontSize == null ? null : style.fontSize! - 0.5,
              backgroundColor: context.colorScheme.primary.withValues(
                alpha: 0.08,
              ),
            ),
          ),
        );
      } else if (token.startsWith('*')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: dashboardSpanStyle(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        final link = RegExp(r'^\[([^\]]+)\]\(([^)]+)\)$').firstMatch(token);
        spans.add(
          TextSpan(
            text: link?.group(1) ?? token,
            style: dashboardSpanStyle(
              color: context.colorScheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: context.colorScheme.primary,
            ),
          ),
        );
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }
}
