import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../account/account.dart';
import '../account/invite_link.dart';
import '../common/branding.dart';
import '../common/dialog.dart';
import '../gvboard/gvboard.dart';
import '../features/form/form_row.dart';
import '../providers/providers.dart';
import '../ui/icons/icons.dart';
import '../ui/ui.dart';

import 'account_knowledge.dart';
import 'account_tickets.dart';

class AccountView extends ConsumerStatefulWidget {
  const AccountView({super.key});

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

  @override
  ConsumerState<AccountView> createState() => _AccountViewState();
}

class _AccountViewState extends ConsumerState<AccountView> {
  /// 账号页数据快照（来自缓存或最新拉取）；null 表示尚无数据（加载中）。
  final ValueNotifier<AccountPageSnapshot?> _snapshot = ValueNotifier(null);

  /// 手动刷新进行中（英雄卡刷新按钮转圈；静默刷新不置位，保持无感）。
  final ValueNotifier<bool> _refreshing = ValueNotifier(false);

  /// 首次可见拉取失败且没有任何数据时置位（界面给出重试行）。
  final ValueNotifier<bool> _failed = ValueNotifier(false);

  /// 当前快照对应的面板 ID；面板切换时重新读对应缓存。
  String? _snapshotOssId;

  /// 防止并发刷新。
  bool _refreshActive = false;

  late final AccountController _controller = ref.read(accountProvider);

  @override
  void initState() {
    super.initState();
    // 每次切到"账号"页都视为一次显示：按缓存时效决定是否静默更新。
    ref.listenManual(currentPageLabelProvider, (_, pageLabel) {
      if (pageLabel == PageLabel.account) {
        unawaited(_onShown());
      }
    });
    // 面板（多线路）切换时快照作废，重新读对应面板的缓存。
    _controller.addListener(_handleAccountChanged);
    unawaited(_onShown());
  }

  @override
  void dispose() {
    _controller.removeListener(_handleAccountChanged);
    _snapshot.dispose();
    _refreshing.dispose();
    _failed.dispose();
    super.dispose();
  }

  void _handleAccountChanged() {
    final api = _controller.api;
    final ossId = api?.config.ossId ?? '';
    if (ossId != _snapshotOssId) {
      unawaited(_onShown());
    }
  }

  /// 一次"显示"账号页：优先用缓存渲染（离线也一样），然后按 24 小时时效
  /// 决定是否静默更新；更新失败保持缓存零提示。
  Future<void> _onShown() async {
    final controller = ref.read(accountProvider);
    final api = controller.api;
    if (api == null) return;
    final ossId = api.config.ossId;
    if (_snapshotOssId != ossId) {
      _snapshotOssId = ossId;
      final cached = await AccountPageCache.load(ossId);
      if (!mounted) return;
      if (cached != null) {
        _snapshot.value = cached;
        _failed.value = false;
      }
    }
    // 离线只读缓存不拉取：有缓存就完整展示，没有才留空。
    if (controller.value.isOffline) return;
    final snapshot = _snapshot.value;
    if (snapshot == null) {
      // 没有缓存：可见地临时拉取一次（失败给出重试行）。
      await _refresh(showError: false);
    } else if (snapshot.isStale()) {
      // 缓存超过 24 小时：后台静默更新，成功无感刷新，失败保持缓存零提示。
      await _refresh(silent: true);
    }
  }

  /// 拉取最新数据并更新快照与缓存。
  ///
  /// [silent] 为 true 时全程无感知（超期缓存的后台更新）；[showError] 为
  /// true 时失败给出提示（手动刷新）。
  Future<void> _refresh({bool silent = false, bool showError = false}) async {
    final controller = ref.read(accountProvider);
    final api = controller.api;
    if (api == null || controller.value.isOffline || _refreshActive) return;
    _refreshActive = true;
    if (!silent) _refreshing.value = true;
    try {
      var overview = await api.invite();
      final plans = await api.plans();
      // 每次拉到最新数据都检查邀请码；一个都没有时自动补建一个再取一次。
      if (overview.codes.every((code) => code.code.isEmpty)) {
        await api.generateInviteCode();
        overview = await api.invite();
      }
      final snapshot = AccountPageSnapshot(
        overview: overview,
        plans: plans,
        savedAt: DateTime.now(),
      );
      _snapshotOssId = api.config.ossId;
      // 缓存落盘不依赖页面是否还挂着：切走后完成的拉取，下次打开也要能
      // 直接用缓存渲染，而不是再拉一遍。
      await AccountPageCache.save(api.config.ossId, snapshot);
      if (!mounted) return;
      _snapshot.value = snapshot;
      _failed.value = false;
    } on Object catch (error) {
      // 静默刷新失败保持缓存展示，不给任何提示；手动刷新失败才提示。
      if (showError && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('刷新失败：$error')));
      }
      if (!silent && _snapshot.value == null && mounted) {
        _failed.value = true;
      }
    } finally {
      _refreshActive = false;
      // 页面可能在拉取途中被卸载，此时通知器已销毁，不能再写。
      if (!silent && mounted) _refreshing.value = false;
    }
  }

  /// 手动补建邀请码后只重取概览，同步快照与缓存。
  Future<void> _reloadOverview() async {
    final controller = ref.read(accountProvider);
    final api = controller.api;
    if (api == null || controller.value.isOffline) return;
    try {
      final overview = await api.invite();
      final current = _snapshot.value;
      if (current == null || !mounted) return;
      final updated = AccountPageSnapshot(
        overview: overview,
        plans: current.plans,
        savedAt: DateTime.now(),
      );
      _snapshot.value = updated;
      await AccountPageCache.save(api.config.ossId, updated);
    } on Object {
      // 概览同步失败无感；下次刷新会再次对齐。
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(accountProvider);
    return AnimatedBuilder(
      animation: Listenable.merge([
        controller,
        _snapshot,
        _refreshing,
        _failed,
      ]),
      builder: (context, _) {
        final state = controller.value;
        final api = controller.api;
        final media = MediaQuery.of(context);
        return ColoredBox(
          color: SurfaceLevel.page.colorOf(context.colorScheme),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
              // 与商店页顶部按钮同款：状态栏高度 + QuickActionsLayout.topPadding。
              top: media.padding.top + QuickActionsLayout.topPadding,
              bottom: 16 + context.bottomInset,
            ),
            children: [
              // 邀请与佣金是账号页的第一眼：在线时绝对置顶；离线时若有缓存
              // 也照常展示（只是不再拉取），完全无缓存才隐藏。
              if (api != null && (!state.isOffline || _snapshot.value != null))
                _InviteSection(
                  api: api,
                  snapshot: _snapshot.value,
                  userBalance: state.user?.balance,
                  failed: _failed.value,
                  refreshing: _refreshing.value,
                  onRetry: () => unawaited(_refresh(showError: false)),
                  onManualRefresh: () => unawaited(_refresh(showError: true)),
                  onOverviewChanged: _reloadOverview,
                ),
              _AccountProfileCard(
                controller: controller,
                state: state,
                onLogout: () => AccountView._logout(ref),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 邀请与佣金：渐变英雄卡、佣金播报、邀请链接卡、三胶囊操作、概览与明细。
///
/// 数据来自 [AccountPageSnapshot]（缓存或最新拉取），本组件只负责展示与操作。
class _InviteSection extends StatelessWidget {
  const _InviteSection({
    required this.api,
    required this.snapshot,
    required this.userBalance,
    required this.failed,
    required this.refreshing,
    required this.onRetry,
    required this.onManualRefresh,
    required this.onOverviewChanged,
  });

  final GvboardApi api;

  /// null 表示尚无数据：显示加载行；拉取失败时 [failed] 给出重试行。
  final AccountPageSnapshot? snapshot;

  /// 当前账户余额（分）：可用佣金为 0 而余额非 0 时，概览改显示"可用余额"。
  /// 无用户信息（未拉到）时为 null，按可用佣金处理。
  final int? userBalance;
  final bool failed;

  /// 手动刷新进行中（英雄卡右上角按钮转圈）。
  final bool refreshing;
  final VoidCallback onRetry;
  final VoidCallback onManualRefresh;

  /// 手动补建邀请码后通知上层同步快照与缓存。
  final Future<void> Function() onOverviewChanged;

  @override
  Widget build(BuildContext context) {
    final snapshot = this.snapshot;
    if (snapshot == null) {
      return generateSection(
        items: [
          if (failed)
            ListItem(
              title: const Text('邀请信息加载失败'),
              subtitle: const Text('点击重试，或稍后再来'),
              trailing: IconButton(
                tooltip: '重试',
                onPressed: onRetry,
                icon: const GlyphIcon(AppGlyphs.refresh),
              ),
              onTap: onRetry,
            )
          else
            const ListItem(title: Text('正在加载邀请信息…')),
        ],
      );
    }
    final overview = snapshot.overview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 佣金播报放最顶端：像一条进页即见的"动态公告条"。
        _buildTicker(snapshot),
        _InviteHero(
          overview: overview,
          commissionLoop: api.config.inviteCommissionLoop,
          refreshing: refreshing,
          onInvite: () => _inviteNow(context, overview),
          onCopyLink: () => _copyLink(context, overview),
          onRefresh: onManualRefresh,
        ),
        _linkSection(context, overview),
        _actionPills(context, overview),
        _overviewSection(context, overview),
      ],
    );
  }

  /// 佣金播报：金额来自真实套餐价 × 佣金比例，同一天内播放顺序稳定。
  Widget _buildTicker(AccountPageSnapshot snapshot) {
    final overview = snapshot.overview;
    final messages = commissionTickerMessages(
      plans: snapshot.plans,
      commissionRate: overview.commissionRate,
      seed: _todaySeed(),
    );
    if (messages.isEmpty) return const SizedBox.shrink();
    return Padding(
      // 顶端位置：上间距交给页面级 padding，只留与英雄卡之间的呼吸感。
      // 与商店页顶部按钮同款：与下方内容隔 QuickActionsLayout.contentGap。
      padding: const EdgeInsets.only(bottom: QuickActionsLayout.contentGap),
      child: _CommissionTicker(messages: messages),
    );
  }

  String _firstCode(GvboardInviteOverview overview) => overview.codes
      .map((entry) => entry.code)
      .firstWhere((code) => code.isNotEmpty, orElse: () => '');

  /// 远程 OSS 的 `invite_url` 模板；留空时回退到打包时 branding.yaml 的
  /// `website_url`，仍未填写则拼出裸邀请码。
  String _linkFor(String code) => buildInviteLink(
    template: api.config.inviteUrl,
    fallbackSiteUrl: defaultWebsiteUrl,
    code: code,
  );

  Future<void> _copy(BuildContext context, String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// 第一个邀请码；一个都没有时先静默生成一个再同步上层快照。
  Future<String> _ensureCode(GvboardInviteOverview overview) async {
    final code = _firstCode(overview);
    if (code.isNotEmpty) return code;
    return _createCode();
  }

  Future<String> _createCode() async {
    final result = await api.generateInviteCode();
    final raw = result['code'] ?? result['url'] ?? result['link'];
    final code = raw == null ? '' : '$raw';
    await onOverviewChanged();
    return code;
  }

  Future<void> _copyLink(
    BuildContext context,
    GvboardInviteOverview overview,
  ) async {
    try {
      final code = await _ensureCode(overview);
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      if (context.mounted) {
        await _copy(context, _linkFor(code), '邀请链接已复制，快去分享给好友吧');
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _inviteNow(
    BuildContext context,
    GvboardInviteOverview overview,
  ) async {
    try {
      final code = await _ensureCode(overview);
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      if (context.mounted) {
        await _copy(context, _linkFor(code), '邀请链接已复制，快去分享给好友吧');
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _copyShareText(
    BuildContext context,
    GvboardInviteOverview overview,
  ) async {
    try {
      final code = await _ensureCode(overview);
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      final text = inviteShareText(
        appName: api.config.brand.name,
        link: _linkFor(code),
      );
      if (context.mounted) {
        await _copy(context, text, '邀请文案已复制');
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _copyInviteCode(
    BuildContext context,
    GvboardInviteOverview overview,
  ) async {
    try {
      final code = await _ensureCode(overview);
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      if (context.mounted) {
        await _copy(context, code, '邀请码已复制');
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _showQr(
    BuildContext context,
    GvboardInviteOverview overview,
  ) async {
    // 在 await 前把富文本样式取好：跨异步间隙后不再触碰 context。
    final baseStyle = AppTextStyle.subheadline.of(context);
    final boldStyle = AppTextStyle.subheadline.of(context, emphasized: true);
    try {
      final code = await _ensureCode(overview);
      if (code.isEmpty) {
        throw const GvboardApiException('邀请码生成失败，请稍后再试');
      }
      await dialogs.showQrCode(
        title: '邀请二维码',
        data: _linkFor(code),
        message: Text.rich(
          TextSpan(
            style: baseStyle,
            children: [
              const TextSpan(text: '浏览器扫描二维码可打开带邀请的注册页面。\n'),
              const TextSpan(text: '请勿使用 '),
              TextSpan(text: 'qq/微信/支付宝', style: boldStyle),
              const TextSpan(text: ' 扫描邀请码！'),
            ],
          ),
          textAlign: TextAlign.center,
        ),
      );
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  /// 邀请链接卡：一条完整链接，点行或点复制图标都一键复制。
  Widget _linkSection(BuildContext context, GvboardInviteOverview overview) {
    final code = _firstCode(overview);
    final link = code.isEmpty ? '' : _linkFor(code);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ListHeader(title: '邀请链接'),
        CommonCard(
          shape: AppShape.md,
          padding: EdgeInsets.zero,
          onPressed: () => _copyLink(context, overview),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    link.isEmpty ? '生成邀请码后自动拼出完整链接' : link,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(
                          color: link.isEmpty
                              ? context.colorScheme.onSurface.opacity50
                              : null,
                        ),
                  ),
                ),
                if (link.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: '复制邀请链接',
                    onPressed: () => _copyLink(context, overview),
                    icon: const GlyphIcon(AppGlyphs.copy),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 三个等宽胶囊：二维码 / 复制文案 / 复制邀请码。
  Widget _actionPills(BuildContext context, GvboardInviteOverview overview) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          _pill(context, '二维码', () => _showQr(context, overview)),
          const SizedBox(width: 10),
          _pill(context, '复制文案', () => _copyShareText(context, overview)),
          const SizedBox(width: 10),
          _pill(context, '复制邀请码', () => _copyInviteCode(context, overview)),
        ],
      ),
    );
  }

  Widget _pill(
    BuildContext context,
    String label,
    Future<void> Function() onPressed,
  ) {
    final colorScheme = context.colorScheme;
    return Expanded(
      child: Material(
        color: colorScheme.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppRadius.full,
          side: BorderSide(color: colorScheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onPressed(),
          child: SizedBox(
            height: 40,
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote.of(context, emphasized: true),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 佣金概览卡：2×2 四格（可用/待确认/累计/比例），底部入口打开佣金明细。
  /// 可用格：佣金为 0 且账户余额非 0 时改显示"可用余额"（取余额金额）；
  /// 二者都是 0（或余额未知）时保持"可用佣金"。
  Widget _overviewSection(
    BuildContext context,
    GvboardInviteOverview overview,
  ) {
    final colorScheme = context.colorScheme;
    final balance = userBalance;
    final showBalanceInstead =
        overview.commissionBalance == 0 && balance != null && balance != 0;
    Widget cell(String label, String value, [Color? color]) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurface.opacity50),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.title3
                  .of(context, emphasized: true)
                  .copyWith(color: color ?? colorScheme.onSurface),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ListHeader(title: '佣金概览'),
        CommonCard(
          shape: AppShape.md,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: cell(
                        showBalanceInstead ? '可用余额' : '可用佣金',
                        '¥${AccountView._money(showBalanceInstead ? balance : overview.commissionBalance)}',
                        colorScheme.success,
                      ),
                    ),
                    const VerticalDivider(width: 1, indent: 8, endIndent: 8),
                    Expanded(
                      child: cell(
                        '待确认佣金',
                        '¥${AccountView._money(overview.pendingCommission)}',
                        colorScheme.warning,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: cell(
                        '累计佣金',
                        '¥${AccountView._money(overview.totalCommission)}',
                      ),
                    ),
                    const VerticalDivider(width: 1, indent: 8, endIndent: 8),
                    Expanded(
                      child: cell(
                        '佣金比例',
                        '${overview.commissionRate}%',
                        colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              InkWell(
                onTap: () => unawaited(_showCommissionSheet(context)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Text(
                        '查看佣金明细',
                        style: AppTextStyle.footnote
                            .of(context, emphasized: true)
                            .copyWith(color: colorScheme.primary),
                      ),
                      GlyphIcon(
                        AppGlyphs.chevronForward,
                        color: colorScheme.primary,
                        size: 14,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 佣金明细收进底部弹层：分页加载，不再占用页面长度。
  Future<void> _showCommissionSheet(BuildContext context) async {
    await showFormSheet<void>(
      context: context,
      builder: (sheetContext) => _CommissionDetailSheet(api: api),
    );
  }

  /// 同一天内稳定的随机种子，让播报顺序每天一换、当天不跳变。
  static int _todaySeed() {
    final now = DateTime.now();
    return now.year * 10000 + now.month * 100 + now.day;
  }
}

/// 佣金明细弹层：按页拉取，到底自动出现“加载更多”。
class _CommissionDetailSheet extends StatefulWidget {
  const _CommissionDetailSheet({required this.api});

  final GvboardApi api;

  @override
  State<_CommissionDetailSheet> createState() => _CommissionDetailSheetState();
}

class _CommissionDetailSheetState extends State<_CommissionDetailSheet> {
  static const _pageSize = 20;

  late Future<List<GvboardCommissionEntry>> _future;
  var _page = 1;
  var _loadingMore = false;
  var _hasMore = false;

  @override
  void initState() {
    super.initState();
    _future = _fetch(1);
  }

  Future<List<GvboardCommissionEntry>> _fetch(int page) async {
    final entries = await widget.api.commissions(current: page);
    _hasMore = entries.length == _pageSize;
    return entries;
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final existing = await _future;
      final next = await _fetch(_page + 1);
      _page += 1;
      if (mounted) {
        setState(() => _future = Future.value([...existing, ...next]));
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CommonScaffold(
      title: '佣金明细',
      body: ListView(
        padding: const EdgeInsets.symmetric(
          horizontal: 16,
        ).copyWith(top: 16, bottom: 16 + context.bottomInset),
        children: [
          FutureBuilder<List<GvboardCommissionEntry>>(
            future: _future,
            builder: (context, snapshot) {
              final entries = snapshot.data ?? const <GvboardCommissionEntry>[];
              return generateSection(
                items: [
                  if (snapshot.hasError)
                    ListItem(title: Text('佣金明细加载失败：${snapshot.error}')),
                  if (entries.isEmpty &&
                      !snapshot.hasError &&
                      snapshot.connectionState != ConnectionState.waiting)
                    const ListItem(title: Text('暂无佣金明细')),
                  for (final entry in entries)
                    ListItem(
                      title: Text(entry.tradeNo),
                      subtitle: Text(
                        '订单 ¥${AccountView._money(entry.orderAmount)} · ${DateTime.fromMillisecondsSinceEpoch(entry.createdAt * 1000)}',
                      ),
                      trailing: Text(
                        '+¥${AccountView._money(entry.amount)}',
                        style: context.listTitleStyle.copyWith(
                          color: context.colorScheme.success,
                        ),
                      ),
                    ),
                  if (entries.isNotEmpty && _hasMore)
                    ListItem(
                      title: Text(_loadingMore ? '正在加载…' : '加载更多佣金明细'),
                      onTap: _loadingMore ? null : _loadMore,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 渐变英雄卡：邀请页的第一眼。配色为固定品牌紫，白字在深浅两种主题下都成立。
class _InviteHero extends StatelessWidget {
  const _InviteHero({
    required this.overview,
    required this.commissionLoop,
    required this.refreshing,
    required this.onInvite,
    required this.onCopyLink,
    required this.onRefresh,
  });

  final GvboardInviteOverview overview;

  /// 远程 OSS 的返佣模式：true=循环返佣，false=首单返佣，null=默认文案。
  final bool? commissionLoop;

  /// 手动刷新进行中：右上角按钮变为转圈。
  final bool refreshing;
  final Future<void> Function() onInvite;
  final Future<void> Function() onCopyLink;
  final VoidCallback onRefresh;

  static const _gradientColors = [Color(0xFF6D5BF6), Color(0xFFA855F7)];

  @override
  Widget build(BuildContext context) {
    final rate = overview.commissionRate;
    final subtitle = rate > 0
        ? switch (commissionLoop) {
            true => '好友注册后，从好友的每一单消费中获得 $rate% 佣金',
            false => '好友注册后，从好友的首单消费中获得 $rate% 佣金',
            _ => '好友注册后，你获得 $rate% 佣金',
          }
        : '邀请好友，一起畅联世界';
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
                      _refreshButton(),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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
                      const SizedBox(width: 10),
                      Expanded(
                        child: _chip(
                          context,
                          '累计 ¥${AccountView._money(overview.totalCommission)}',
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
                          label: '复制链接',
                          filled: false,
                          onPressed: () => onCopyLink(),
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

  /// 右上角的手动刷新：主动拉取最新数据；进行中显示转圈。
  Widget _refreshButton() {
    if (refreshing) {
      return const SizedBox(
        width: 32,
        height: 32,
        child: Center(
          child: CommonCircleLoading(size: 16, color: Colors.white),
        ),
      );
    }
    return IconButton(
      tooltip: '更新邀请数据',
      onPressed: onRefresh,
      icon: const GlyphIcon(AppGlyphs.refresh, color: Colors.white, size: 18),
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
        style: AppTextStyle.caption1.of(context).copyWith(color: Colors.white),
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
                    color: filled ? const Color(0xFF17171C) : Colors.white,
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

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );

  late TextStyle _baseStyle;
  late TextScaler _scaler;
  var _segment = '';
  var _loopWidth = 0.0;

  /// 播报文字允许的最大字体缩放：无障碍拉到最大时限制在 1.5 倍以内，
  /// 避免文字被固定高度的滚动窗口裁切。
  static const _maxTextScale = 1.5;

  /// 滚动窗口的实测行高（默认 20，字体放大时随实测行高增长）。
  var _lineHeight = 0.0;

  TextScaler get _effectiveScaler =>
      _scaler.clamp(maxScaleFactor: _maxTextScale);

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
    final scaler = _effectiveScaler;
    final painter = TextPainter(
      text: TextSpan(text: _segment, style: _baseStyle),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final loop = painter.width + _gap;
    final lineHeight = painter.height > 20
        ? painter.height.ceilToDouble()
        : 20.0;
    if ((loop - _loopWidth).abs() < 0.5 &&
        (lineHeight - _lineHeight).abs() < 0.5) {
      return;
    }
    setState(() {
      _loopWidth = loop;
      _lineHeight = lineHeight;
    });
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
            textScaler: _effectiveScaler,
            style: textStyle,
          )
        : AnimatedBuilder(
            animation: _controller,
            builder: (context, _) => ClipRect(
              child: SizedBox(
                height: _lineHeight,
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
                            textScaler: _effectiveScaler,
                            style: textStyle,
                          ),
                          const SizedBox(width: _gap),
                          Text(
                            segment,
                            maxLines: 1,
                            softWrap: false,
                            textScaler: _effectiveScaler,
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

/// 账户卡片：邮箱 + 在线状态 + 余额 + 统计，以及并入了原先分散在页面各处的
/// 操作（刷新订阅/重置订阅链接/发起工单/修改密码/退出登录）。
class _AccountProfileCard extends StatefulWidget {
  const _AccountProfileCard({
    required this.controller,
    required this.state,
    required this.onLogout,
  });

  final AccountController controller;
  final AccountState state;
  final Future<void> Function() onLogout;

  @override
  State<_AccountProfileCard> createState() => _AccountProfileCardState();
}

class _AccountProfileCardState extends State<_AccountProfileCard> {
  /// 统计仅在登录时拉取；失败时静默降级为只显示可管理订阅数。
  Future<GvboardUserStat>? _stat;

  @override
  void initState() {
    super.initState();
    if (widget.state.user != null && widget.controller.api != null) {
      _stat = widget.controller.dashboardStat();
    }
  }

  bool get _online => widget.controller.api != null && !widget.state.isOffline;

  @override
  Widget build(BuildContext context) {
    final user = widget.state.user;
    final colorScheme = context.colorScheme;
    final email = user?.email ?? '未获取账号信息';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ListHeader(title: '账户'),
        CommonCard(
          shape: AppShape.md,
          // 顶部留白比底部略大：账号与余额离卡片顶端稍远一点。
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          child: _MiddleEllipsisText(
                            email,
                            style: AppTextStyle.subheadline.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: ShapeDecoration(
                            color: widget.state.isOffline
                                ? colorScheme.warning
                                : colorScheme.success,
                            shape: AppShape.circle,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (user != null) ...[
                    const SizedBox(width: 12),
                    Text(
                      '余额',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.onSurface.opacity50),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '¥${AccountView._money(user.balance)}',
                      style: AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                  ],
                ],
              ),
              if (user != null) ...[
                const SizedBox(height: 8),
                _statLine(context, user),
              ],
              const SizedBox(height: 12),
              Divider(
                height: 1,
                thickness: 1,
                color: colorScheme.onSurface.opacity12,
              ),
              _actions(context),
            ],
          ),
        ),
      ],
    );
  }

  Widget _statLine(BuildContext context, GvboardUserInfo user) {
    return FutureBuilder<GvboardUserStat>(
      future: _stat,
      builder: (context, snapshot) {
        final stat = snapshot.data;
        var text = '可管理订阅 ${user.subscriptionLimit}';
        if (stat != null) {
          text += '　·　待支付订单 ${stat.pendingOrders}　·　未关闭工单 ${stat.openTickets}';
        }
        return Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          // 无障碍大字体下限制缩放，保证整行始终完整可见。
          textScaler: MediaQuery.textScalerOf(
            context,
          ).clamp(maxScaleFactor: 1.2),
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: context.colorScheme.onSurface.opacity50),
        );
      },
    );
  }

  /// 五个操作各占一行：横向图标+文字，整行可点。
  Widget _actions(BuildContext context) {
    final colorScheme = context.colorScheme;
    final online = _online;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          _actionTile(
            context,
            label: '刷新订阅',
            glyph: AppGlyphs.refresh,
            onTap: online ? _refreshSubscriptions : null,
          ),
          _actionGap(),
          _actionTile(
            context,
            label: '重置链接',
            glyph: AppGlyphs.reset,
            onTap: online
                ? () => unawaited(_guardAction(_resetSubscriptionLink))
                : null,
          ),
          _actionGap(),
          _actionTile(
            context,
            label: '发起工单',
            glyph: AppGlyphs.compose,
            onTap: online
                ? () => unawaited(_guardAction(() => _openTicketFlow(context)))
                : null,
          ),
          _actionGap(),
          _actionTile(
            context,
            label: '查看教程',
            glyph: AppGlyphs.textShort,
            // 有缓存离线也能看，所以不要求在线。
            onTap: widget.controller.api == null
                ? null
                : () => unawaited(_guardAction(() => _openKnowledge(context))),
          ),
          _actionGap(),
          _actionTile(
            context,
            label: '修改密码',
            glyph: AppGlyphs.password,
            onTap: online
                ? () => unawaited(
                    _guardAction(
                      () => AccountView._changePassword(
                        context,
                        widget.controller,
                      ),
                    ),
                  )
                : null,
          ),
          _actionGap(),
          _actionTile(
            context,
            label: '退出登录',
            glyph: AppGlyphs.logout,
            foreground: colorScheme.error,
            onTap: () => unawaited(_guardAction(() => _confirmLogout(context))),
          ),
        ],
      ),
    );
  }

  /// 开弹层/弹窗类动作的防抖：一个动作进行中（含弹层开着）时忽略再次点按，
  /// 避免快速连点叠出多个弹层。"刷新订阅"是纯数据操作，不在此列。
  bool _actionBusy = false;

  Future<void> _guardAction(Future<void> Function() action) async {
    if (_actionBusy) return;
    _actionBusy = true;
    try {
      await action();
    } finally {
      _actionBusy = false;
    }
  }

  Widget _actionGap() => const SizedBox(height: 8);

  Widget _actionTile(
    BuildContext context, {
    required String label,
    required Glyph glyph,
    required VoidCallback? onTap,
    Color? foreground,
  }) {
    return _AccountActionTile(
      label: label,
      glyph: glyph,
      onTap: onTap,
      foreground: foreground,
    );
  }

  Future<void> _refreshSubscriptions() async {
    try {
      await widget.controller.fetchSubscriptions();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('订阅已刷新')));
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  /// 重置当前选中订阅的链接；没有订阅时先拉取，再退而选第一个。
  Future<void> _resetSubscriptionLink() async {
    final controller = widget.controller;
    var subscriptions = controller.subscriptions;
    if (subscriptions.isEmpty) {
      try {
        subscriptions = await controller.fetchSubscriptions();
      } on Object catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$error')));
        }
        return;
      }
    }
    final target =
        controller.selectedSubscription ??
        (subscriptions.isEmpty ? null : subscriptions.first);
    if (target == null) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂无可用订阅')));
      }
      return;
    }
    if (!mounted) return;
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
    if (confirmed != true || !mounted) return;
    try {
      await controller.resetSubscriptionSecurity(target.id);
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

  /// 教程页：知识库缓存优先，离线也能看。
  Future<void> _openKnowledge(BuildContext context) async {
    final api = widget.controller.api;
    if (api == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AccountKnowledgePage(api: api)),
    );
  }

  /// 发起工单：先查一次工单列表——已有未关闭工单就直接进工单页（查看/
  /// 回复/关闭），否则直接弹创建表单；后端限制同一用户只能有一个未关闭工单。
  Future<void> _openTicketFlow(BuildContext context) async {
    final api = widget.controller.api;
    if (api == null) return;
    List<GvboardTicket>? tickets;
    try {
      tickets = await api.tickets();
    } on Object {
      // 列表拉取失败不拦截：直接弹创建表单，真正的错误在提交时提示。
    }
    if (!context.mounted) return;
    if (tickets case [final open, ...] when open.isOpen) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => AccountTicketsPage(api: api)),
      );
      return;
    }
    await showCreateTicketSheet(context: context, api: api);
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await dialogs.showCommonDialog<bool>(
      context: context,
      child: Builder(
        builder: (context) => CommonDialog(
          title: '退出登录？',
          destructive: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('退出'),
            ),
          ],
          child: const Text('退出后需要重新登录才能继续使用。'),
        ),
      ),
    );
    if (confirmed == true) {
      await widget.onLogout();
    }
  }
}

/// 账户卡片里的操作行：一个按钮独占一行，图标在左、文字在右，整行可点。
/// 视觉与仪表盘的 QuickActionButton 同一套 token（卡面、描边、禁用态）。
class _AccountActionTile extends StatelessWidget {
  const _AccountActionTile({
    required this.label,
    required this.glyph,
    required this.onTap,
    this.foreground,
  });

  final String label;
  final Glyph glyph;
  final VoidCallback? onTap;

  /// 覆盖图标与文字的颜色；用于破坏性操作（如退出登录）的强调色。
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final enabled = onTap != null;
    final iconColor = enabled
        ? (foreground ?? colorScheme.onSurfaceVariant)
        : colorScheme.onSurfaceVariant.withValues(alpha: .38);
    final textColor = enabled
        ? (foreground ?? colorScheme.onSurface)
        : colorScheme.onSurface.withValues(alpha: .38);
    return Material(
      color: SurfaceLevel.card.colorOf(colorScheme),
      shape: AppShape.all(12).copyWith(
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: .4),
        ),
      ),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          child: Row(
            children: [
              GlyphIcon(glyph, size: 18, color: iconColor),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: textColor),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 带中间省略号的文本：超宽时保留开头与结尾（邮箱场景保住域名后缀），
/// 省略号落在中间，而不是像默认 ellipsis 那样砍掉末尾。
class _MiddleEllipsisText extends StatelessWidget {
  const _MiddleEllipsisText(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        var display = text;
        if (_widthOf(text, style, scaler) > maxWidth && text.contains('@')) {
          display = _truncate(context, text, maxWidth, scaler);
        }
        return Text(
          display,
          maxLines: 1,
          overflow: display == text ? TextOverflow.ellipsis : TextOverflow.clip,
          textScaler: scaler,
          style: style,
        );
      },
    );
  }

  String _truncate(
    BuildContext context,
    String text,
    double maxWidth,
    TextScaler scaler,
  ) {
    final at = text.indexOf('@');
    if (at <= 0) return text;
    final local = text.substring(0, at);
    final domain = text.substring(at);
    // 连域名都放不下时，退回普通尾部省略。
    if (_widthOf(domain, style, scaler) > maxWidth) return text;
    var keep = local.length;
    while (keep > 0) {
      final candidate = '${local.substring(0, keep)}…$domain';
      if (_widthOf(candidate, style, scaler) <= maxWidth) return candidate;
      keep -= 1;
    }
    return '…$domain';
  }

  double _widthOf(String value, TextStyle style, TextScaler scaler) {
    final painter = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    return painter.width;
  }
}
