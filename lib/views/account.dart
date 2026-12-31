import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../account/account.dart';
import '../account/invite_link.dart';
import '../common/constant.dart';
import '../common/dialog.dart';
import '../gvboard/gvboard.dart';
import '../features/form/form_row.dart';
import '../pages/internal_browser.dart';
import '../providers/providers.dart';
import '../ui/icons/icons.dart';
import '../ui/ui.dart';

class AccountView extends ConsumerWidget {
  const AccountView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(accountProvider);
    return ValueListenableBuilder<AccountState>(
      valueListenable: controller,
      builder: (context, state, _) =>
          _buildPage(context, ref, controller, state),
    );
  }

  Widget _buildPage(
    BuildContext context,
    WidgetRef ref,
    AccountController controller,
    AccountState state,
  ) {
    final api = controller.api;
    final email = state.user?.email ?? '未获取账号信息';
    return CommonScaffold(
      title: dedicatedClientBuild ? '账号' : '我的',
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
          top: context.contentTopPadding,
          bottom: 16 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.account),
                title: Text(email),
              ),
              ListItem(
                leading: GlyphIcon(
                  state.isOffline ? AppGlyphs.warning : AppGlyphs.vpn,
                ),
                title: Text(state.isOffline ? '离线模式' : '在线'),
              ),
              if (state.user != null)
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.wallet),
                  title: Text('账户余额：${_money(state.user!.balance)}'),
                  subtitle: Text('可管理订阅数：${state.user!.subscriptionLimit}'),
                ),
              if (state.user != null && api != null && !state.isOffline)
                _UserStatSection(controller: controller),
            ],
          ),
          if (api != null && !state.isOffline) _InviteSection(api: api),
          _DeferredSection(
            title: '套餐与订阅',
            glyph: AppGlyphs.profiles,
            child: _SubscriptionsSection(
              controller: controller,
              online: !state.isOffline,
            ),
          ),
          generateSection(
            title: '支持',
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.language),
                title: const Text('访问官网'),
                onTap: () => InternalBrowserPage.open(
                  context,
                  state.oss?.siteUrl.isNotEmpty == true
                      ? state.oss!.siteUrl
                      : defaultWebsiteUrl,
                  title: '官网',
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.send),
                title: const Text('联系客服'),
                onTap: () =>
                    _customerService(context, state.oss?.customerService.url),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.password),
                title: const Text('修改密码'),
                onTap: () => _changePassword(context, controller),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.logout),
                title: const Text('退出登录'),
                onTap: () => _logout(ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _money(num amount) => (amount / 100).toStringAsFixed(2);

  static Future<void> _changePassword(
    BuildContext context,
    AccountController controller,
  ) async {
    final oldPassword = TextEditingController();
    final newPassword = TextEditingController();
    final confirmPassword = TextEditingController();
    await showFormSheet<void>(
      context: context,
      builder: (sheetContext) => CommonScaffold(
        title: '修改密码',
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: '修改密码',
          onPressed: () async {
            if (oldPassword.text.isEmpty || newPassword.text.length < 8) {
              ScaffoldMessenger.of(sheetContext).showSnackBar(
                const SnackBar(content: Text('请填写当前密码，新密码至少 8 位')),
              );
              return;
            }
            if (newPassword.text != confirmPassword.text) {
              ScaffoldMessenger.of(
                sheetContext,
              ).showSnackBar(const SnackBar(content: Text('两次输入的新密码不一致')));
              return;
            }
            try {
              await controller.changePassword(
                oldPassword: oldPassword.text,
                newPassword: newPassword.text,
              );
              if (sheetContext.mounted) Navigator.of(sheetContext).pop();
            } on Object catch (error) {
              if (sheetContext.mounted) {
                ScaffoldMessenger.of(
                  sheetContext,
                ).showSnackBar(SnackBar(content: Text('$error')));
              }
            }
          },
        ),
        body: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
            top: sheetContext.contentTopPadding,
            bottom: 16 + sheetContext.bottomInset,
          ),
          children: [
            generateSection(
              items: [
                FormRow(
                  title: '当前密码',
                  trailing: FormRowSecretTextField(controller: oldPassword),
                ),
                FormRow(
                  title: '新密码',
                  trailing: FormRowSecretTextField(controller: newPassword),
                ),
                FormRow(
                  title: '确认新密码',
                  trailing: FormRowSecretTextField(controller: confirmPassword),
                ),
              ],
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      // showFormSheet 异常中断时也必须释放控制器，避免明文密码滞留内存。
      oldPassword.dispose();
      newPassword.dispose();
      confirmPassword.dispose();
    });
  }

  static Future<void> _logout(WidgetRef ref) async {
    final profiles = ref.read(profilesProvider);
    for (final profile in profiles) {
      if (profile.label.startsWith('$appName ')) {
        await ref
            .read(profilesActionProvider.notifier)
            .deleteProfile(profile.id);
      }
    }
    await ref.read(accountProvider).logout();
  }

  static Future<void> _customerService(
    BuildContext context,
    String? url,
  ) async {
    final target = url == null || url.isEmpty ? defaultCustomerServiceUrl : url;
    await InternalBrowserPage.open(context, target, title: '客服');
  }
}

/// 邀请与佣金：渐变英雄卡、佣金播报、一键复制的完整邀请链接、概览与明细。
///
/// 仅在在线且拿到 API 时展示；离线时整个区块隐藏，不影响其余账号功能。
class _InviteSection extends StatefulWidget {
  const _InviteSection({required this.api});

  final GvboardApi api;

  @override
  State<_InviteSection> createState() => _InviteSectionState();
}

class _InviteSectionState extends State<_InviteSection> {
  late Future<GvboardInviteOverview> _overview;
  late Future<List<Map<String, dynamic>>> _plans;
  late Future<List<GvboardCommissionEntry>> _commissions;
  var _commissionPage = 1;
  var _loadingMoreCommissions = false;
  var _hasMoreCommissions = true;

  @override
  void initState() {
    super.initState();
    _overview = widget.api.invite();
    _plans = widget.api.plans();
    _commissions = widget.api.commissions().then((entries) {
      _hasMoreCommissions = entries.length == 20;
      return entries;
    });
  }

  /// 远程 OSS 的 `invite_url` 模板；留空时由客户端回退到面板同源注册页。
  String _linkFor(String code) => buildInviteLink(
    template: widget.api.config.inviteUrl,
    fallbackOrigin: _fallbackOrigin,
    code: code,
  );

  String get _fallbackOrigin {
    final apis = widget.api.config.apis;
    if (apis.isEmpty) return '';
    return Uri.tryParse(apis.first.baseUrl)?.origin ?? '';
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// 已有邀请码则直接用；一个都没有时先静默生成一个再拼链接。
  Future<String> _ensureLink(GvboardInviteOverview overview) async {
    final code = overview.codes
        .map((entry) => entry.code)
        .firstWhere((code) => code.isNotEmpty, orElse: () => '');
    if (code.isNotEmpty) return _linkFor(code);
    final created = await _createCode();
    if (created.isEmpty) {
      throw const GvboardApiException('邀请码生成失败，请稍后再试');
    }
    return _linkFor(created);
  }

  Future<String> _createCode() async {
    final result = await widget.api.generateInviteCode();
    final raw = result['code'] ?? result['url'] ?? result['link'];
    final code = raw == null ? '' : '$raw';
    if (mounted) {
      setState(() => _overview = widget.api.invite());
    }
    return code;
  }

  Future<void> _inviteNow(GvboardInviteOverview overview) async {
    try {
      final link = await _ensureLink(overview);
      await _copy(link, '邀请链接已复制，快去分享给好友吧');
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _copyShareText(GvboardInviteOverview overview) async {
    try {
      final link = await _ensureLink(overview);
      final text = inviteShareText(
        appName: widget.api.config.brand.name,
        link: link,
      );
      await _copy(text, '邀请文案已复制');
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _generateNewCode() async {
    try {
      final code = await _createCode();
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      await _copy(_linkFor(code), '新邀请码已生成，完整链接已复制');
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _showQr(GvboardInviteOverview overview) async {
    try {
      final link = await _ensureLink(overview);
      await dialogs.showQrCode(
        title: '邀请二维码',
        data: link,
        message: '好友扫码即可打开注册页，邀请码会自动填入',
      );
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  void _refreshOverview() {
    setState(() => _overview = widget.api.invite());
  }

  Future<void> _loadMoreCommissions() async {
    if (_loadingMoreCommissions || !_hasMoreCommissions) return;
    setState(() => _loadingMoreCommissions = true);
    try {
      final existing = await _commissions;
      final nextPage = _commissionPage + 1;
      final next = await widget.api.commissions(current: nextPage);
      _commissionPage = nextPage;
      _hasMoreCommissions = next.length == 20;
      if (mounted) {
        setState(() {
          _commissions = Future.value([...existing, ...next]);
        });
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _loadingMoreCommissions = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<GvboardInviteOverview>(
      future: _overview,
      builder: (context, snapshot) {
        final overview = snapshot.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (overview == null)
              generateSection(
                items: [
                  if (snapshot.hasError)
                    ListItem(
                      title: const Text('邀请信息加载失败'),
                      subtitle: Text('${snapshot.error}'),
                      trailing: IconButton(
                        tooltip: '重试',
                        onPressed: _refreshOverview,
                        icon: const GlyphIcon(AppGlyphs.refresh),
                      ),
                      onTap: _refreshOverview,
                    )
                  else
                    const ListItem(title: Text('正在加载邀请信息…')),
                ],
              )
            else ...[
              _InviteHero(
                overview: overview,
                onInvite: () => _inviteNow(overview),
                onCopyText: () => _copyShareText(overview),
              ),
              _buildTicker(overview),
              generateSection(title: '邀请链接', items: _linkItems(overview)),
              generateSection(title: '佣金概览', items: [_overviewRow(overview)]),
              generateSection(title: '我的邀请码', items: _codeItems(overview)),
            ],
            _commissionsSection(),
          ],
        );
      },
    );
  }

  /// 佣金播报：金额来自真实套餐价 × 佣金比例，同一天内播放顺序稳定。
  Widget _buildTicker(GvboardInviteOverview overview) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _plans,
      builder: (context, snapshot) {
        final messages = commissionTickerMessages(
          plans: snapshot.data ?? const [],
          commissionRate: overview.commissionRate,
          seed: _todaySeed(),
        );
        if (messages.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 6),
          child: _CommissionTicker(messages: messages),
        );
      },
    );
  }

  List<Widget> _linkItems(GvboardInviteOverview overview) {
    final code = overview.codes
        .map((entry) => entry.code)
        .firstWhere((code) => code.isNotEmpty, orElse: () => '');
    final link = code.isEmpty ? '' : _linkFor(code);
    return [
      ListItem(
        leading: const GlyphIcon(AppGlyphs.link),
        title: Text(
          link.isEmpty ? '生成邀请码后自动拼出完整链接' : link,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: const Text('一键复制，好友打开即可注册'),
        onTap: link.isEmpty
            ? () => _inviteNow(overview)
            : () => _copy(link, '邀请链接已复制，快去分享给好友吧'),
        trailing: link.isEmpty
            ? null
            : IconButton(
                tooltip: '复制邀请链接',
                onPressed: () => _copy(link, '邀请链接已复制，快去分享给好友吧'),
                icon: const GlyphIcon(AppGlyphs.copy),
              ),
      ),
      ListItem(
        leading: const GlyphIcon(AppGlyphs.qrCode),
        title: const Text('二维码邀请'),
        subtitle: const Text('好友扫码即可注册，邀请码自动填入'),
        onTap: () => _showQr(overview),
      ),
      ListItem(
        leading: const GlyphIcon(AppGlyphs.send),
        title: const Text('复制邀请文案'),
        subtitle: const Text('复制一条带邀请链接的分享话术'),
        onTap: () => _copyShareText(overview),
      ),
      ListItem(
        leading: const GlyphIcon(AppGlyphs.add),
        title: const Text('生成新邀请码'),
        subtitle: const Text('生成后自动复制新的完整链接'),
        onTap: () => _generateNewCode(),
      ),
    ];
  }

  Widget _overviewRow(GvboardInviteOverview overview) {
    return ListItem(
      leading: const GlyphIcon(AppGlyphs.wallet),
      title: Text('邀请人数：${overview.invitees}'),
      subtitle: Text(
        '佣金比例 ${overview.commissionRate}% · 累计 ¥${AccountView._money(overview.totalCommission)} '
        '· 可用 ¥${AccountView._money(overview.commissionBalance)} '
        '· 待确认 ¥${AccountView._money(overview.pendingCommission)}',
      ),
    );
  }

  List<Widget> _codeItems(GvboardInviteOverview overview) {
    final codes = overview.codes;
    return [
      if (codes.isEmpty)
        const ListItem(title: Text('暂无可用邀请码，点击“生成新邀请码”创建')),
      for (final inviteCode in codes)
        ListItem(
          leading: const GlyphIcon(AppGlyphs.key),
          title: Text(inviteCode.code),
          subtitle: Text('访问 ${inviteCode.views} 次'),
          onTap: () =>
              _copy(_linkFor(inviteCode.code), '邀请链接已复制，快去分享给好友吧'),
          trailing: IconButton(
            tooltip: '复制邀请链接',
            onPressed: () =>
                _copy(_linkFor(inviteCode.code), '邀请链接已复制，快去分享给好友吧'),
            icon: const GlyphIcon(AppGlyphs.copy),
          ),
        ),
    ];
  }

  Widget _commissionsSection() {
    return FutureBuilder<List<GvboardCommissionEntry>>(
      future: _commissions,
      builder: (context, snapshot) {
        final entries = snapshot.data ?? const [];
        return generateSection(
          title: '佣金明细（${entries.length}）',
          items: [
            for (final entry in entries)
              ListItem(
                title: Text(entry.tradeNo),
                subtitle: Text(
                  '订单 ¥${AccountView._money(entry.orderAmount)} · ${DateTime.fromMillisecondsSinceEpoch(entry.createdAt * 1000)}',
                ),
                trailing: Text('+¥${AccountView._money(entry.amount)}'),
              ),
            if (entries.isNotEmpty && _hasMoreCommissions)
              ListItem(
                title: Text(_loadingMoreCommissions ? '正在加载…' : '加载更多佣金明细'),
                onTap: _loadingMoreCommissions ? null : _loadMoreCommissions,
              ),
            if (snapshot.hasError)
              ListItem(title: Text('佣金明细加载失败：${snapshot.error}')),
          ],
        );
      },
    );
  }

  /// 同一天内稳定的随机种子，让播报顺序每天一换、当天不跳变。
  static int _todaySeed() {
    final now = DateTime.now();
    return now.year * 10000 + now.month * 100 + now.day;
  }
}

/// 渐变英雄卡：邀请页的第一眼。配色为固定品牌紫，白字在深浅两种主题下都成立。
class _InviteHero extends StatelessWidget {
  const _InviteHero({
    required this.overview,
    required this.onInvite,
    required this.onCopyText,
  });

  final GvboardInviteOverview overview;
  final Future<void> Function() onInvite;
  final Future<void> Function() onCopyText;

  static const _gradientColors = [Color(0xFF6D5BF6), Color(0xFFA855F7)];

  @override
  Widget build(BuildContext context) {
    final rate = overview.commissionRate;
    return Material(
      color: Colors.transparent,
      shape: AppShape.lg,
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: const ShapeDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: _gradientColors,
          ),
          shape: AppShape.lg,
        ),
        child: Stack(
          children: [
            Positioned(
              top: -24,
              right: -32,
              child: Container(
                width: 140,
                height: 140,
                decoration: const ShapeDecoration(
                  color: Color(0x12FFFFFF),
                  shape: AppShape.circle,
                ),
              ),
            ),
            Positioned(
              bottom: -34,
              right: 44,
              child: Container(
                width: 96,
                height: 96,
                decoration: const ShapeDecoration(
                  color: Color(0x0FFFFFFF),
                  shape: AppShape.circle,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const GlyphIcon(
                        AppGlyphs.sparkle,
                        color: Colors.white,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '邀请好友，躺着赚佣金',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline
                              .of(context, emphasized: true)
                              .copyWith(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    rate > 0 ? '好友注册消费后，你获得 $rate% 佣金' : '邀请好友，一起畅联世界',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: Colors.white.opacity80),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _chip(context, '已邀请 ${overview.invitees} 人'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _chip(
                          context,
                          '累计 ¥${AccountView._money(overview.totalCommission)}',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _chip(
                          context,
                          '可用 ¥${AccountView._money(overview.commissionBalance)}',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: _button(
                          context,
                          label: '立即邀请好友',
                          filled: true,
                          onPressed: () => onInvite(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _button(
                          context,
                          label: '复制文案',
                          filled: false,
                          onPressed: () => onCopyText(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
      decoration: ShapeDecoration(
        color: Colors.white.opacity16,
        shape: AppShape.full,
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyle.caption1
            .of(context)
            .copyWith(color: Colors.white),
      ),
    );
  }

  Widget _button(
    BuildContext context, {
    required String label,
    required bool filled,
    required Future<void> Function() onPressed,
  }) {
    return Material(
      color: filled ? Colors.white : Colors.white.opacity12,
      shape: RoundedSuperellipseBorder(
        borderRadius: AppRadius.full,
        side: filled
            ? BorderSide.none
            : BorderSide(color: Colors.white.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onPressed(),
        child: SizedBox(
          height: 44,
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.subheadline
                  .of(context, emphasized: true)
                  .copyWith(
                    color: filled
                        ? const Color(0xFF17171C)
                        : Colors.white,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 佣金播报滚动条：一条横向滚动的 marquee。深色主题用亮紫文字、浅色主题用深紫
/// 文字，背景透明度随之调整，保证两种模式下都可读。
class _CommissionTicker extends StatefulWidget {
  const _CommissionTicker({required this.messages});

  final List<String> messages;

  @override
  State<_CommissionTicker> createState() => _CommissionTickerState();
}

class _CommissionTickerState extends State<_CommissionTicker>
    with SingleTickerProviderStateMixin {
  static const _speed = 45.0;
  static const _gap = 48.0;

  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(seconds: 24));

  late TextStyle _baseStyle;
  late TextScaler _scaler;
  var _segment = '';
  var _loopWidth = 0.0;

  @override
  void initState() {
    super.initState();
    _segment = widget.messages.join('　·　');
    _scheduleMeasure();
  }

  @override
  void didUpdateWidget(_CommissionTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.messages, widget.messages)) {
      _segment = widget.messages.join('　·　');
      _scheduleMeasure();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _baseStyle = AppTextStyle.footnote.of(context);
    _scaler = MediaQuery.textScalerOf(context);
    _scheduleMeasure();
  }

  void _scheduleMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  void _measure() {
    if (!mounted) return;
    final painter = TextPainter(
      text: TextSpan(text: _segment, style: _baseStyle),
      textDirection: TextDirection.ltr,
      textScaler: _scaler,
      maxLines: 1,
    )..layout();
    final loop = painter.width + _gap;
    if ((loop - _loopWidth).abs() < 0.5) return;
    setState(() => _loopWidth = loop);
    _controller.duration = Duration(
      milliseconds: (loop / _speed * 1000).round().clamp(4000, 240000),
    );
    _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final dark = colorScheme.brightness == Brightness.dark;
    const accent = Color(0xFF7C6CF8);
    final background = dark ? accent.opacity15 : accent.opacity10;
    final border = dark ? accent.opacity30 : accent.opacity25;
    final foreground = dark ? const Color(0xFFCDC3FF) : const Color(0xFF6D28D9);
    final textStyle = _baseStyle.copyWith(color: foreground);
    final segment = _segment;

    final content = MediaQuery.disableAnimationsOf(context) || _loopWidth <= 0
        ? Text(
            segment,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          )
        : AnimatedBuilder(
            animation: _controller,
            builder: (context, _) => ClipRect(
              child: SizedBox(
                height: 20,
                child: Stack(
                  children: [
                    Positioned(
                      left: -_controller.value * _loopWidth,
                      top: 0,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            segment,
                            maxLines: 1,
                            softWrap: false,
                            style: textStyle,
                          ),
                          const SizedBox(width: _gap),
                          Text(
                            segment,
                            maxLines: 1,
                            softWrap: false,
                            style: textStyle,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

    return Semantics(
      label: '佣金动态：${widget.messages.first}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: ShapeDecoration(
          color: background,
          shape: RoundedSuperellipseBorder(
            borderRadius: AppRadius.full,
            side: BorderSide(color: border),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: const ShapeDecoration(
                color: Color(0xFFFFD60A),
                shape: AppShape.circle,
              ),
              alignment: Alignment.center,
              child: Text(
                '¥',
                style: AppTextStyle.custom(
                  context,
                  size: 10,
                  leading: 10,
                  weight: FontWeight.w700,
                ).copyWith(color: const Color(0xFF7A5C00)),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 6,
              height: 6,
              decoration: ShapeDecoration(
                color: colorScheme.success,
                shape: AppShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }
}

class _SubscriptionsSection extends StatefulWidget {
  const _SubscriptionsSection({required this.controller, required this.online});

  final AccountController controller;
  final bool online;

  @override
  State<_SubscriptionsSection> createState() => _SubscriptionsSectionState();
}

class _DeferredSection extends StatefulWidget {
  const _DeferredSection({
    required this.title,
    required this.glyph,
    required this.child,
  });

  final String title;
  final Glyph glyph;
  final Widget child;

  @override
  State<_DeferredSection> createState() => _DeferredSectionState();
}

class _DeferredSectionState extends State<_DeferredSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      generateSection(
        items: [
          ListItem(
            leading: GlyphIcon(widget.glyph),
            title: Text(widget.title),
            trailing: GlyphIcon(
              _expanded ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
            ),
            onTap: () => setState(() => _expanded = !_expanded),
          ),
        ],
      ),
      if (_expanded) widget.child,
    ],
  );
}

class _UserStatSection extends StatefulWidget {
  const _UserStatSection({required this.controller});

  final AccountController controller;

  @override
  State<_UserStatSection> createState() => _UserStatSectionState();
}

class _UserStatSectionState extends State<_UserStatSection> {
  late Future<GvboardUserStat> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.dashboardStat();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<GvboardUserStat>(
      future: _future,
      builder: (context, snapshot) {
        final stat = snapshot.data;
        if (stat == null) return const SizedBox.shrink();
        return ListItem(
          leading: const GlyphIcon(AppGlyphs.target),
          title: Text('邀请 ${stat.invitees} 人'),
          subtitle: Text(
            '待支付订单 ${stat.pendingOrders} · 未关闭工单 ${stat.openTickets}',
          ),
        );
      },
    );
  }
}

class _SubscriptionsSectionState extends State<_SubscriptionsSection> {
  late Future<List<GvboardSubscription>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.fetchSubscriptions();
  }

  Future<void> _refresh() async {
    setState(() {
      _future = widget.controller.fetchSubscriptions();
    });
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AccountState>(
      valueListenable: widget.controller,
      builder: (context, _, _) => FutureBuilder<List<GvboardSubscription>>(
        future: _future,
        builder: (context, snapshot) {
          final subscriptions =
              snapshot.data ?? widget.controller.subscriptions;
          if (snapshot.connectionState != ConnectionState.done &&
              subscriptions.isEmpty) {
            return const ListItem(
              leading: GlyphIcon(AppGlyphs.profiles),
              title: Text('正在加载订阅…'),
            );
          }
          return generateGroup([
            if (subscriptions.isNotEmpty)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.receipt),
                title: Text(
                  '当前：${widget.controller.selectedSubscription?.name ?? '未选择'}',
                ),
              ),
            if (subscriptions.isEmpty) const ListItem(title: Text('暂无订阅信息')),
            for (final subscription in subscriptions)
              ListItem(
                title: Text(subscription.name),
                subtitle: Text(_summary(subscription)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.controller.selectedSubscription?.id ==
                        subscription.id)
                      const SelectionBadge(),
                    IconButton(
                      tooltip: '订阅详情',
                      onPressed: () => _showDetails(subscription),
                      icon: const GlyphIcon(AppGlyphs.info),
                    ),
                    if (widget.online)
                      IconButton(
                        tooltip: '重置订阅链接',
                        onPressed: () => _reset(subscription),
                        icon: const GlyphIcon(AppGlyphs.reset),
                      ),
                  ],
                ),
                onTap: widget.online
                    ? () =>
                          widget.controller.selectSubscription(subscription.id)
                    : null,
              ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: const Text('刷新订阅'),
              onTap: widget.online ? _refresh : null,
            ),
          ]);
        },
      ),
    );
  }

  String _summary(GvboardSubscription item) {
    final status = item.banned
        ? '已停用'
        : item.isExpired
        ? '已过期'
        : item.expiredAt == null
        ? '长期有效'
        : '到期：${DateTime.fromMillisecondsSinceEpoch(item.expiredAt! * 1000)}';
    final used = item.upload + item.download;
    return '$status\n上行 ${_bytes(item.upload)} · 下行 ${_bytes(item.download)}\n已用 ${_bytes(used)} / ${_bytes(item.transferEnable)} · 在线设备 ${item.aliveIp}/${item.deviceLimit ?? '不限'}';
  }

  String _bytes(int value) {
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var amount = value.toDouble();
    var unit = 0;
    while (amount >= 1024 && unit < units.length - 1) {
      amount /= 1024;
      unit++;
    }
    return '${amount.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  Future<void> _showDetails(GvboardSubscription subscription) async {
    late final GvboardSubscription detail;
    try {
      detail = widget.online
          ? await widget.controller.fetchSubscription(subscription.id) ??
                subscription
          : subscription;
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
      return;
    }
    if (!mounted) return;
    await dialogs.showCommonDialog(
      context: context,
      child: Builder(
        builder: (context) => CommonDialog(
          title: detail.name,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
          child: Text(_summary(detail)),
        ),
      ),
    );
  }

  Future<void> _reset(GvboardSubscription subscription) async {
    final confirmed = await dialogs.showCommonDialog<bool>(
      context: context,
      child: Builder(
        builder: (context) => CommonDialog(
          title: '重置订阅链接？',
          destructive: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('重置'),
            ),
          ],
          child: const Text('旧链接将失效，需要重新同步订阅。'),
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.controller.resetSubscriptionSecurity(subscription.id);
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('订阅链接已重置')));
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }
}
