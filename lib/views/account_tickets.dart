import 'dart:async' show unawaited;

import 'package:material_ui/material_ui.dart';

import '../common/common.dart';
import '../features/form/form_row.dart';
import '../gvboard/gvboard.dart';
import '../ui/icons/icons.dart';
import '../ui/ui.dart';

/// 工单中心的整页入口：列表 + 新建/刷新，行进详情。
/// 与商店的订单页同一套结构（CommonScaffold + FutureBuilder + 卡片列表）。
class AccountTicketsPage extends StatefulWidget {
  const AccountTicketsPage({required this.api, super.key});

  final GvboardApi api;

  @override
  State<AccountTicketsPage> createState() => _AccountTicketsPageState();
}

class _AccountTicketsPageState extends State<AccountTicketsPage> {
  late var _tickets = widget.api.tickets();
  bool _creating = false;

  void _refresh() => setState(() {
    _tickets = widget.api.tickets();
  });

  Future<void> _create() async {
    if (_creating) return;
    _creating = true;
    try {
      await showCreateTicketSheet(context: context, api: widget.api);
      // 回来后无论是否创建成功都刷新一次，与订单页的详情回跳同款。
      if (mounted) _refresh();
    } finally {
      _creating = false;
    }
  }

  @override
  Widget build(BuildContext context) => CommonScaffold(
    title: '工单',
    iconActions: [
      IconButtonData(
        glyph: AppGlyphs.compose,
        tooltip: '新建工单',
        onPressed: _create,
      ),
      IconButtonData(
        glyph: AppGlyphs.refresh,
        tooltip: '刷新工单',
        onPressed: _refresh,
      ),
    ],
    body: FutureBuilder<List<GvboardTicket>>(
      future: _tickets,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CommonCircleLoading());
        }
        if (snapshot.hasError) {
          return NullStatus(
            label: '工单加载失败',
            illustration: NullStatusIllustration.error,
            action: TextButton(onPressed: _refresh, child: const Text('重试')),
          );
        }
        final tickets = snapshot.data ?? const <GvboardTicket>[];
        if (tickets.isEmpty) {
          return NullStatus(
            label: '暂无工单',
            action: TextButton(
              onPressed: () => unawaited(_create()),
              child: const Text('发起工单'),
            ),
          );
        }
        return ListView.separated(
          padding: EdgeInsets.fromLTRB(
            16,
            context.contentTopPadding,
            16,
            16 + context.bottomInset,
          ),
          itemCount: tickets.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final ticket = tickets[index];
            return CommonCard(
              shape: AppShape.lg,
              padding: const EdgeInsets.all(14),
              onPressed: () async {
                await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => AccountTicketDetailPage(
                      api: widget.api,
                      ticketId: ticket.id,
                    ),
                  ),
                );
                if (mounted) _refresh();
              },
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          ticket.subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listTitleStyle,
                        ),
                        Text(
                          _date(context, ticket.createdAt),
                          style: context.listCaptionStyle,
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    spacing: 4,
                    children: [
                      Text(
                        _statusLabel(ticket),
                        style: context.listCaptionStyle.copyWith(
                          color: ticket.isOpen
                              ? context.colorScheme.primary
                              : context.colorScheme.onSurface.opacity50,
                        ),
                      ),
                      Text(
                        _levelLabel(ticket.level),
                        style: context.listCaptionStyle.copyWith(
                          color: switch (ticket.level) {
                            2 => context.colorScheme.error,
                            1 => context.colorScheme.warning,
                            _ => context.colorScheme.onSurface.opacity50,
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}

/// 工单详情：消息按时间正序排列，用户消息靠右、客服靠左；
/// 开放中的工单可回复与关闭（操作入口在顶栏）。
class AccountTicketDetailPage extends StatefulWidget {
  const AccountTicketDetailPage({
    required this.api,
    required this.ticketId,
    super.key,
  });

  final GvboardApi api;
  final int ticketId;

  @override
  State<AccountTicketDetailPage> createState() =>
      _AccountTicketDetailPageState();
}

class _AccountTicketDetailPageState extends State<AccountTicketDetailPage> {
  late var _ticket = widget.api.ticket(widget.ticketId);

  /// 回复/关闭的防抖：动作进行中（含弹层、确认框开着）时忽略再次点按。
  bool _busy = false;

  void _refresh() => setState(() {
    _ticket = widget.api.ticket(widget.ticketId);
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<GvboardTicket>(
      future: _ticket,
      builder: (context, snapshot) {
        final ticket = snapshot.data;
        final open = ticket != null && ticket.isOpen;
        return CommonScaffold(
          title: '工单详情',
          iconActions: [
            if (open)
              IconButtonData(
                glyph: AppGlyphs.compose,
                tooltip: '回复',
                onPressed: () => unawaited(_reply()),
              ),
            if (open)
              IconButtonData(
                glyph: AppGlyphs.close,
                tooltip: '关闭工单',
                onPressed: () => unawaited(_close()),
              ),
          ],
          body: snapshot.connectionState != ConnectionState.done
              ? const Center(child: CommonCircleLoading())
              : snapshot.hasError
              ? NullStatus(
                  label: '工单加载失败',
                  illustration: NullStatusIllustration.error,
                  action: TextButton(
                    onPressed: _refresh,
                    child: const Text('重试'),
                  ),
                )
              : _messages(context, ticket!),
        );
      },
    );
  }

  Widget _messages(BuildContext context, GvboardTicket ticket) {
    if (ticket.messages.isEmpty) {
      return const NullStatus(label: '暂无消息');
    }
    final colorScheme = context.colorScheme;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        16,
        context.contentTopPadding,
        16,
        16 + context.bottomInset,
      ),
      itemCount: ticket.messages.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final message = ticket.messages[index];
        final mine = message.isMe;
        return Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .72,
            ),
            child: Column(
              crossAxisAlignment: mine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Material(
                  color: mine
                      ? colorScheme.primaryContainer
                      : colorScheme.surfaceContainerHigh,
                  shape: AppShape.md,
                  elevation: 0,
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(
                      message.message,
                      style: AppTextStyle.subheadline.of(context),
                    ),
                  ),
                ),
                Text(
                  _date(context, message.createdAt),
                  style: context.listCaptionStyle.copyWith(
                    color: colorScheme.onSurface.opacity50,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _reply() async {
    if (_busy) return;
    _busy = true;
    try {
      await showFormSheet<void>(
        context: context,
        builder: (sheetContext) =>
            _ReplyTicketSheet(api: widget.api, ticketId: widget.ticketId),
      );
      if (mounted) _refresh();
    } finally {
      _busy = false;
    }
  }

  Future<void> _close() async {
    if (_busy) return;
    _busy = true;
    try {
      final confirmed = await dialogs.showCommonDialog<bool>(
        context: context,
        child: Builder(
          builder: (context) => CommonDialog(
            title: '关闭工单？',
            destructive: true,
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('关闭'),
              ),
            ],
            child: const Text('关闭后不能再回复，问题未解决请先等待客服回复。'),
          ),
        ),
      );
      if (confirmed != true || !mounted) return;
      try {
        await widget.api.closeTicket(widget.ticketId);
        if (mounted) _refresh();
      } on Object catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(ticketErrorText(error))));
        }
      }
    } finally {
      _busy = false;
    }
  }
}

/// 新建工单的表单弹层：主题 + 优先级 + 内容，确认后调创建接口。
/// 返回 true 表示创建成功（调用方据此刷新列表）。
/// 表单状态由 [_CreateTicketSheet] 自己持有，退场动画期间不会释放控制器。
Future<bool> showCreateTicketSheet({
  required BuildContext context,
  required GvboardApi api,
}) async {
  final created = await showFormSheet<bool>(
    context: context,
    builder: (sheetContext) => _CreateTicketSheet(api: api),
  );
  return created ?? false;
}

class _CreateTicketSheet extends StatefulWidget {
  const _CreateTicketSheet({required this.api});

  final GvboardApi api;

  @override
  State<_CreateTicketSheet> createState() => _CreateTicketSheetState();
}

class _CreateTicketSheetState extends State<_CreateTicketSheet> {
  final _subject = TextEditingController();
  final _message = TextEditingController();

  /// 优先级默认"中"。
  var _level = 1;
  var _busy = false;

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_subject.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请填写工单主题')));
      return;
    }
    if (_message.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请填写工单内容')));
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.api.createTicket(
        subject: _subject.text.trim(),
        level: _level,
        message: _message.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(ticketErrorText(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(
      title: '发起工单',
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: '提交',
        onPressed: () => unawaited(_submit()),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
          top: context.contentTopPadding,
          bottom: 16 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              FormRow(
                title: '主题',
                trailing: FormRowTextField(
                  controller: _subject,
                  hintText: '一句话描述问题',
                  inputFormatters: TextInputLimits.limit(255),
                ),
              ),
              FormRow(
                title: '优先级',
                trailing: Text(
                  _levelLabel(_level),
                  style: AppTextStyle.body.of(context),
                ),
                onPressed: () async {
                  final selected = await _pickLevel(context, _level);
                  if (selected != null && mounted) {
                    setState(() => _level = selected);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          generateSection(
            items: [
              // 内容用多行输入框：输入较多时随内容长高，始终看得见全文。
              DecorationListItem(
                title: TextField(
                  controller: _message,
                  minLines: 4,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  inputFormatters: TextInputLimits.limit(10000),
                  decoration: const InputDecoration.collapsed(
                    border: NoInputBorder(),
                    hintText: '详细描述问题与期望的处理方式',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 回复工单的表单弹层：一条补充消息，发送成功后关闭并刷新详情。
class _ReplyTicketSheet extends StatefulWidget {
  const _ReplyTicketSheet({required this.api, required this.ticketId});

  final GvboardApi api;
  final int ticketId;

  @override
  State<_ReplyTicketSheet> createState() => _ReplyTicketSheetState();
}

class _ReplyTicketSheetState extends State<_ReplyTicketSheet> {
  final _message = TextEditingController();
  var _busy = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    if (_message.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请填写回复内容')));
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.api.replyTicket(
        widget.ticketId,
        message: _message.text.trim(),
      );
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(ticketErrorText(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(
      title: '回复工单',
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: '发送',
        onPressed: () => unawaited(_send()),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
          top: context.contentTopPadding,
          bottom: 16 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              // 回复内容同样用多行输入框，长回复时随内容长高。
              DecorationListItem(
                title: TextField(
                  controller: _message,
                  minLines: 4,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  inputFormatters: TextInputLimits.limit(10000),
                  decoration: const InputDecoration.collapsed(
                    border: NoInputBorder(),
                    hintText: '补充问题细节',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 优先级选择弹窗：与支付方式选择同一套可选中卡片样式。
Future<int?> _pickLevel(BuildContext context, int current) {
  return dialogs.showCommonDialog<int>(
    context: context,
    child: StatefulBuilder(
      builder: (context, setDialogState) => CommonDialog(
        title: '选择优先级',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(current),
            child: const Text('确定'),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (value, label) in const [(0, '低'), (1, '中'), (2, '高')])
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: CommonCard(
                  shape: AppShape.md,
                  isSelected: current == value,
                  onPressed: () => setDialogState(() => current = value),
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(label, style: context.listTitleStyle),
                      ),
                      if (current == value) const SelectionCheck(),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// 工单错误提示：把服务端英文报错映射成可理解的中文，未知消息原样透出。
String ticketErrorText(Object error) {
  if (error is! GvboardApiException) return '$error';
  final message = error.message;
  if (message.contains('other unresolved tickets')) {
    return '还有未关闭的工单，请先等待客服回复或关闭现有工单';
  }
  if (message.contains('purchase a plan')) {
    return '需要先购买套餐才能发起工单';
  }
  if (message.contains('not allowed at present')) {
    return '当前不允许发起工单，请联系管理员';
  }
  if (message.contains('closed and cannot be replied')) {
    return '工单已关闭，不能再回复';
  }
  if (message.contains('technical enginneer')) {
    return '已提交，请等待客服回复后再继续发送';
  }
  if (message.contains('subject cannot be empty')) return '请填写工单主题';
  if (message.contains('subject cannot exceed')) return '主题不能超过 255 个字符';
  if (message.contains('Message cannot be empty')) return '请填写内容';
  if (message.contains('Message is too long')) return '内容过长（最多 10000 字）';
  return message;
}

String _levelLabel(int level) => switch (level) {
  2 => '高',
  1 => '中',
  _ => '低',
};

String _statusLabel(GvboardTicket ticket) {
  if (!ticket.isOpen) return '已关闭';
  return ticket.replyStatus == 0 ? '待客服回复' : '已回复';
}

String _date(BuildContext context, int seconds) {
  if (seconds <= 0) return '—';
  final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  final l10n = MaterialLocalizations.of(context);
  return '${l10n.formatCompactDate(date)} ${l10n.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
}
