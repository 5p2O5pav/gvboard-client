import 'dart:async';
import 'dart:math' as math;

import 'package:gvboard/account/account.dart';
import 'package:gvboard/common/common.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/models/models.dart';
import 'package:gvboard/pages/internal_browser.dart';
import 'package:gvboard/providers/providers.dart';
import 'package:gvboard/state.dart';
import 'package:gvboard/ui/icons/icons.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:gvboard/views/dashboard/style.dart';
import 'package:gvboard/views/proxies/card.dart';
import 'package:gvboard/views/store_intent.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'widgets/dedicated_notice_sheet.dart';

/// The dedicated-client dashboard. Android, Windows and Linux all render this
/// same 360-wide single-column layout; Windows/Linux simply host it in their
/// fixed 380 × 860 window.
class DedicatedDashboardView extends ConsumerWidget {
  const DedicatedDashboardView({super.key});

  static const maxWidth = 360.0;
  static const horizontalPadding = 16.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = DashboardColors.of(context).page;
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: page,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Positioned.fill(
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                  top: media.padding.top + 14,
                  bottom: 12 + 60,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: maxWidth),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: horizontalPadding,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: math.max(
                            0,
                            constraints.maxHeight -
                                media.padding.top -
                                14 -
                                (12 + 60),
                          ),
                        ),
                        child: const IntrinsicHeight(
                          child: Column(
                            children: [
                              _QuickActionsRow(),
                              SizedBox(height: 10),
                              _PlanSummaryCard(),
                              SizedBox(height: 10),
                              _ModeSettingsCard(),
                              Expanded(child: _StartControlZone()),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 12,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: maxWidth),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPadding,
                    ),
                    child: _NodeFloatingBar(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Top shortcuts: 公告 / 官网 / 客服
// ---------------------------------------------------------------------------

class _QuickActionsRow extends ConsumerWidget {
  const _QuickActionsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: _QuickActionButton(
            label: '公告',
            glyph: AppGlyphs.logs,
            onTap: () => showGvboardNotices(context),
          ),
        ),
        Expanded(
          child: _QuickActionButton(
            label: '官网',
            glyph: AppGlyphs.proxies,
            onTap: () {
              final state = account.state;
              final target = state.oss?.siteUrl.isNotEmpty == true
                  ? state.oss!.siteUrl
                  : defaultWebsiteUrl;
              InternalBrowserPage.open(context, target, title: '官网');
            },
          ),
        ),
        Expanded(
          child: _QuickActionButton(
            label: '客服',
            glyph: AppGlyphs.send,
            onTap: () {
              final url = account.state.oss?.customerService.url;
              final target = url == null || url.isEmpty
                  ? defaultCustomerServiceUrl
                  : url;
              InternalBrowserPage.open(context, target, title: '客服');
            },
          ),
        ),
      ],
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({
    required this.label,
    required this.glyph,
    required this.onTap,
  });

  final String label;
  final Glyph glyph;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    return Material(
      color: colors.card,
      shape: AppShape.all(12).copyWith(
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: .4),
        ),
      ),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 5,
            children: [
              GlyphIcon(glyph, size: 15, color: colorScheme.onSurfaceVariant),
              Text(
                label,
                maxLines: 1,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: true)
                    .copyWith(color: colorScheme.onSurface),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Plan / configuration card
// ---------------------------------------------------------------------------

class _PlanSummaryCard extends ConsumerStatefulWidget {
  const _PlanSummaryCard();

  @override
  ConsumerState<_PlanSummaryCard> createState() => _PlanSummaryCardState();
}

class _PlanSummaryCardState extends ConsumerState<_PlanSummaryCard> {
  AccountController? _account;
  AccountStatus? _lastStatus;
  bool _loading = false;
  bool _requested = false;
  final Map<int, int?> _resetMethods = {};
  final Set<int> _loadingResetMethods = {};
  final Set<int> _failedResetMethods = {};

  void _ensureResetMethod(int? planId) {
    if (planId == null ||
        _resetMethods.containsKey(planId) ||
        _loadingResetMethods.contains(planId) ||
        _failedResetMethods.contains(planId)) {
      return;
    }
    final api = _account?.api;
    if (api == null) return;
    _loadingResetMethods.add(planId);
    unawaited(() async {
      final plan = await api.plan(planId);
      if (!mounted) return;
      setState(() {
        _loadingResetMethods.remove(planId);
        if (plan == null) {
          _failedResetMethods.add(planId);
        } else {
          _resetMethods[planId] = (plan['reset_traffic_method'] as num?)
              ?.toInt();
        }
      });
    }());
  }

  @override
  void initState() {
    super.initState();
    _account = ref.read(accountProvider);
    _account!.addListener(_handleAccount);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _account?.removeListener(_handleAccount);
    super.dispose();
  }

  void _handleAccount() {
    final status = _account?.state.status;
    if (status == AccountStatus.online && _lastStatus != AccountStatus.online) {
      _requested = false;
      _refresh();
    }
    _lastStatus = status;
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    final account = _account;
    if (account == null || _loading) return;
    if (_requested && account.state.status == AccountStatus.online) return;
    if (account.state.status != AccountStatus.online) return;
    _requested = true;
    _loading = true;
    try {
      await account.fetchSubscriptions();
    } on Object {
      // keep cached subscriptions
    } finally {
      _loading = false;
      if (mounted) setState(() {});
    }
  }

  void _openStore() {
    storeRenewIntent.value = null;
    ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.store);
  }

  void _renew(GvboardSubscription subscription, {required bool online}) {
    final canRenew =
        online &&
        subscription.planId != null &&
        !subscription.banned &&
        !subscription.isExpired;
    if (!canRenew) {
      _openStore();
      return;
    }
    storeRenewIntent.value = StoreRenewIntent(
      planId: subscription.planId!,
      subscriptionId: subscription.id,
    );
    ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.store);
  }

  void _retry() {
    final account = _account;
    if (account == null) return;
    unawaited(account.reconnect(trigger: ReconnectTrigger.manual));
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider);
    final hasNodeCache = ref.watch(
      profilesProvider.select((profiles) => profiles.isNotEmpty),
    );
    return ValueListenableBuilder<AccountState>(
      valueListenable: account,
      builder: (context, state, _) {
        final subscriptions = account.subscriptions;
        final subscription =
            account.selectedSubscription ??
            (subscriptions.isEmpty ? null : subscriptions.first);
        final Widget front;
        if (subscription == null) {
          final loading =
              state.status == AccountStatus.loading ||
              _loading ||
              (state.status == AccountStatus.online && !_requested);
          front = _EmptyPlanCard(loading: loading, onOpenStore: _openStore);
        } else {
          _ensureResetMethod(subscription.planId);
          final online =
              state.status == AccountStatus.online && !state.isOffline;
          front = _PlanCardBody(
            subscription: subscription,
            resetTrafficMethod: subscription.planId == null
                ? null
                : _resetMethods[subscription.planId],
            online: online,
            onRenew: () => _renew(subscription, online: online),
          );
        }
        return _PlanFlipCard(
          flipped: state.isOffline && !state.syncing,
          front: front,
          back: _OfflinePlanCard(
            state: state,
            hasNodeCache: hasNodeCache,
            onRetry: _retry,
          ),
        );
      },
    );
  }
}

class _PlanFlipCard extends StatefulWidget {
  const _PlanFlipCard({
    required this.flipped,
    required this.front,
    required this.back,
  });

  final bool flipped;
  final Widget front;
  final Widget back;

  @override
  State<_PlanFlipCard> createState() => _PlanFlipCardState();
}

class _PlanFlipCardState extends State<_PlanFlipCard>
    with SingleTickerProviderStateMixin {
  static const _flipDuration = Duration(milliseconds: 460);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _flipDuration,
    value: widget.flipped ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = context.motionDuration(_flipDuration);
    _controller.duration = duration;
    if (duration == Duration.zero) {
      _controller.value = widget.flipped ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant _PlanFlipCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.flipped == oldWidget.flipped) return;
    if (context.disableAnimations) {
      _controller.value = widget.flipped ? 1 : 0;
    } else if (widget.flipped) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final value = _controller.value;
        final showBack = value >= .5;
        final frontTransform = Matrix4.identity()
          ..setEntry(3, 2, 0.001)
          ..rotateY(value * math.pi);
        final backTransform = Matrix4.identity()
          ..setEntry(3, 2, 0.001)
          ..rotateY((value - 1) * math.pi);
        return Stack(
          key: const ValueKey('plan-flip-card'),
          clipBehavior: Clip.none,
          children: [
            IgnorePointer(
              ignoring: showBack,
              child: ExcludeSemantics(
                excluding: showBack,
                child: ExcludeFocus(
                  excluding: showBack,
                  child: Opacity(
                    key: const ValueKey('plan-front-face'),
                    opacity: showBack ? 0 : 1,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: frontTransform,
                      child: widget.front,
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !showBack,
                child: ExcludeSemantics(
                  excluding: !showBack,
                  child: ExcludeFocus(
                    excluding: !showBack,
                    child: Opacity(
                      key: const ValueKey('plan-back-face'),
                      opacity: showBack ? 1 : 0,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: backTransform,
                        child: widget.back,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _OfflinePlanCard extends StatelessWidget {
  const _OfflinePlanCard({
    required this.state,
    required this.hasNodeCache,
    required this.onRetry,
  });

  final AccountState state;
  final bool hasNodeCache;
  final VoidCallback onRetry;

  static String _stageLabel(ReconnectStage stage) => switch (stage) {
    ReconnectStage.refreshingOss => '正在更新服务器配置…',
    ReconnectStage.checkingSession => '正在验证登录状态…',
    ReconnectStage.switchingApi => '正在切换可用线路…',
    ReconnectStage.signingIn => '正在登录服务器…',
    ReconnectStage.loadingUser => '正在同步账号信息…',
  };

  static String _buttonLabel(ReconnectTrigger trigger) => switch (trigger) {
    ReconnectTrigger.auto => '正在自动重连…',
    ReconnectTrigger.manual => '正在重新连接…',
  };

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final attempt = state.reconnect;
    final label = attempt != null ? _buttonLabel(attempt.trigger) : '重新连接';
    final onPressed = attempt == null ? onRetry : null;
    final leading = attempt != null
        ? CommonCircleLoading(size: 14, color: colorScheme.onSurfaceVariant)
        : const GlyphIcon(AppGlyphs.refresh, size: 14, fill: 1);
    const message = '离线模式下，不影响使用之前缓存的节点';
    final warn = colors.warn;

    Widget buildButton({required bool expanded}) {
      return SizedBox(
        height: 30,
        width: expanded ? double.infinity : null,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            padding: expanded
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 12),
            shape: AppShape.all(12),
            textStyle: dashboardTextStyle(
              context,
              size: 11,
              weight: FontWeight.w700,
            ),
          ),
          child: Row(
            mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 5,
            children: [leading, Text(label)],
          ),
        ),
      );
    }

    final icon = Container(
      width: 28,
      height: 28,
      decoration: ShapeDecoration(
        color: warn.withValues(alpha: .12),
        shape: AppShape.all(10),
      ),
      child: Center(child: GlyphIcon(AppGlyphs.wifiOff, size: 16, color: warn)),
    );

    final title = Text(
      '离线模式',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTextStyle.headline.of(context, emphasized: true),
    );

    final messageText = Text(
      message,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: dashboardTextStyle(
        context,
        size: 11,
        height: 1.3,
        weight: FontWeight.w600,
        color: colorScheme.onSurfaceVariant,
      ),
    );

    final stageText = attempt == null
        ? null
        : Text(
            _stageLabel(attempt.stage),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dashboardTextStyle(
              context,
              size: 10.5,
              height: 1.2,
              weight: FontWeight.w600,
              color: colorScheme.primary,
            ),
          );

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: ShapeDecoration(
        color: colors.card,
        shape: AppShape.all(28),
        shadows: DashboardShadows.e1(context),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 140;
          if (compact) {
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    icon,
                    const SizedBox(width: 8),
                    Expanded(child: title),
                    const SizedBox(width: 8),
                    buildButton(expanded: false),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: dashboardTextStyle(
                    context,
                    size: 10.5,
                    height: 1.2,
                    weight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                if (stageText != null) ...[
                  const SizedBox(height: 2),
                  stageText,
                ],
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  icon,
                  const SizedBox(width: 8),
                  Expanded(child: title),
                ],
              ),
              const SizedBox(height: 4),
              messageText,
              const SizedBox(height: 6),
              _OfflineInfoPanel(
                hasOssCache: state.hasOssCache,
                hasNodeCache: hasNodeCache,
                lastOnlineAt: state.lastOnlineAt,
              ),
              const Spacer(),
              if (stageText != null) ...[stageText, const SizedBox(height: 4)],
              buildButton(expanded: true),
            ],
          );
        },
      ),
    );
  }
}

class _OfflineInfoPanel extends StatelessWidget {
  const _OfflineInfoPanel({
    required this.hasOssCache,
    required this.hasNodeCache,
    required this.lastOnlineAt,
  });

  final bool hasOssCache;
  final bool hasNodeCache;
  final int? lastOnlineAt;

  static String _formatLastOnline(int? timestamp) {
    if (timestamp == null) return '—';
    final time = DateTime.fromMillisecondsSinceEpoch(timestamp).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final labelStyle = dashboardTextStyle(
      context,
      size: 10.5,
      height: 1.2,
      weight: FontWeight.w600,
      color: colorScheme.onSurfaceVariant,
    );
    final valueStyle = dashboardTextStyle(
      context,
      size: 10.5,
      height: 1.2,
      weight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: colorScheme.onSurface,
    );

    Widget row(String label, Widget trailing) {
      return Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle,
            ),
          ),
          trailing,
        ],
      );
    }

    Widget status(String key, bool cached) {
      return Semantics(
        label: cached ? '已缓存' : '未缓存',
        child: GlyphIcon(
          cached ? AppGlyphs.check : AppGlyphs.close,
          key: ValueKey(key),
          size: 12,
          color: cached ? colors.ok : colorScheme.onSurfaceVariant,
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(color: colors.tone, shape: AppShape.all(12)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          row('OSS 缓存', status('offline-oss-cache-status', hasOssCache)),
          const SizedBox(height: 3),
          row('节点缓存', status('offline-node-cache-status', hasNodeCache)),
          const SizedBox(height: 3),
          row(
            '最后登录',
            Text(
              _formatLastOnline(lastOnlineAt),
              key: const ValueKey('offline-last-login'),
              style: valueStyle,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyPlanCard extends StatelessWidget {
  const _EmptyPlanCard({required this.loading, required this.onOpenStore});

  final bool loading;
  final VoidCallback onOpenStore;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final shape = AppShape.all(28);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: ShapeDecoration(
        color: colors.card,
        shape: shape,
        shadows: DashboardShadows.e1(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _PlanIcon(),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  loading ? '正在加载套餐…' : '暂无可用套餐',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.headline.of(context, emphasized: true),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: OutlinedButton(
              onPressed: onOpenStore,
              child: const Text('前往商店'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanIcon extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final primary = context.colorScheme.primary;
    return Container(
      width: 28,
      height: 28,
      decoration: ShapeDecoration(
        color: primary.withValues(alpha: .1),
        shape: AppShape.all(10),
      ),
      child: Center(child: GlyphIcon(AppGlyphs.vpn, size: 16, color: primary)),
    );
  }
}

class _PlanCardBody extends StatelessWidget {
  const _PlanCardBody({
    required this.subscription,
    required this.resetTrafficMethod,
    required this.online,
    required this.onRenew,
  });

  final GvboardSubscription subscription;
  final int? resetTrafficMethod;
  final bool online;
  final VoidCallback onRenew;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final name = (subscription.planName?.trim().isNotEmpty ?? false)
        ? subscription.planName!.trim()
        : subscription.name;
    final unlimited = subscription.isUnlimitedTime;
    final expired = subscription.isExpired;
    final remainingDays = unlimited || subscription.expiredAt == null
        ? null
        : math.max(
            0,
            DateTime.fromMillisecondsSinceEpoch(
              subscription.expiredAt! * 1000,
            ).difference(DateTime.now()).inDays,
          );
    final soon = !unlimited && !expired && (remainingDays ?? 999) <= 7;
    final (statusText, statusColor, statusBg) = subscription.banned
        ? ('停用', const Color(0xFFB42318), const Color(0xFFFEE4E2))
        : expired
        ? ('过期', const Color(0xFFB42318), const Color(0xFFFEE4E2))
        : soon
        ? ('即将到期', const Color(0xFFB45309), const Color(0xFFFEF0C7))
        : ('生效', const Color(0xFF167A3D), const Color(0xFFDEF7E7));
    final durationText = unlimited ? '∞' : _formatRemaining(remainingDays ?? 0);
    final refreshText = unlimited
        ? '∞'
        : subscription.resetDay == null
        ? '不重置'
        : subscription.resetDay == 0
        ? '今天'
        : '${subscription.resetDay} 天';
    final total = subscription.transferEnable > 0
        ? subscription.transferEnable
        : 0;
    final used = total > 0 ? subscription.usedTraffic.clamp(0, total) : 0;
    final usedShare = total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;
    final totalBase = total > 0
        ? subscription.transferEnable.traffic.show
        : '—';
    final totalLabel = _withResetPeriod(
      totalBase,
      subscription: subscription,
      resetTrafficMethod: resetTrafficMethod,
    );
    final remainingBytes = total > 0 ? total - used : 0;
    final remainingShow = remainingBytes.traffic;
    final usedShow = used.traffic;
    final remainingShare = total > 0 ? 1 - usedShare : 0.0;
    final remainingPercent = total > 0
        ? '${(remainingShare * 100).toStringAsFixed(1)}%'
        : '—';
    final usedPercent = total > 0
        ? '${(usedShare * 100).toStringAsFixed(1)}%'
        : '—';
    final usageColor = total <= 0
        ? colorScheme.onSurfaceVariant
        : usedShare >= .9
        ? const Color(0xFFDC2626)
        : usedShare >= .6
        ? const Color(0xFFD97706)
        : const Color(0xFF16A34A);
    final ctaLabel =
        subscription.planId != null &&
            !subscription.banned &&
            !subscription.isExpired &&
            online
        ? '续费当前套餐'
        : '前往商店';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: ShapeDecoration(
        color: colors.card,
        shape: AppShape.all(28),
        shadows: DashboardShadows.e1(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _PlanIcon(),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.headline.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      totalLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: dashboardTextStyle(
                        context,
                        size: 11.5,
                        height: 1.2,
                        weight: FontWeight.w700,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: ShapeDecoration(
                  color: statusBg,
                  shape: AppShape.full,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Container(
                      width: 5,
                      height: 5,
                      decoration: ShapeDecoration(
                        color: statusColor,
                        shape: AppShape.circle,
                      ),
                    ),
                    Text(
                      statusText,
                      style: dashboardTextStyle(
                        context,
                        size: 9.5,
                        weight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            spacing: 7,
            children: [
              Expanded(
                child: _PlanMetric(label: '剩余时长', value: durationText),
              ),
              Expanded(
                child: _PlanMetric(label: '刷新倒计时', value: refreshText),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _TrafficStat(
                  label: '剩余',
                  value: total > 0 ? remainingShow.value : '—',
                  unit: total > 0 ? remainingShow.unit : '',
                  percent: remainingPercent,
                  percentColor: usageColor,
                  dotColor: usageColor,
                  valueKey: const ValueKey('traffic-remaining-value'),
                  percentKey: const ValueKey('traffic-remaining-percent'),
                ),
              ),
              Container(
                width: 1,
                height: 31,
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                color: colorScheme.outlineVariant.withValues(alpha: .45),
              ),
              Expanded(
                child: _TrafficStat(
                  label: '已用',
                  value: total > 0 ? usedShow.value : '—',
                  unit: total > 0 ? usedShow.unit : '',
                  percent: usedPercent,
                  percentColor: usageColor,
                  dotColor: colorScheme.outlineVariant,
                  alignEnd: true,
                  valueKey: const ValueKey('traffic-used-value'),
                  percentKey: const ValueKey('traffic-used-percent'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipPath(
            clipper: ShapeBorderClipper(shape: AppShape.full),
            child: LinearProgressIndicator(
              minHeight: 7,
              value: remainingShare,
              backgroundColor: colorScheme.outlineVariant.withValues(alpha: .3),
              valueColor: AlwaysStoppedAnimation(usageColor),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 30,
            child: FilledButton(
              onPressed: onRenew,
              style: FilledButton.styleFrom(
                padding: EdgeInsets.zero,
                shape: AppShape.all(12),
                textStyle: dashboardTextStyle(
                  context,
                  size: 11,
                  weight: FontWeight.w700,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 5,
                children: [
                  Text(ctaLabel),
                  const GlyphIcon(AppGlyphs.chevronForward, size: 12, fill: 1),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _formatRemaining(int days) {
    if (days <= 0) return '0 天';
    return '$days 天';
  }

  static String _withResetPeriod(
    String amount, {
    required GvboardSubscription subscription,
    required int? resetTrafficMethod,
  }) {
    if (amount == '—' || subscription.isUnlimitedTime) return amount;
    final period = switch (resetTrafficMethod) {
      0 || 1 => '/月',
      3 || 4 => '/年',
      2 => '',
      _ =>
        subscription.resetDay == null
            ? ''
            : subscription.resetDay! > 31
            ? '/年'
            : '/月',
    };
    return '$amount$period';
  }
}

class _TrafficStat extends StatelessWidget {
  const _TrafficStat({
    required this.label,
    required this.value,
    required this.unit,
    required this.percent,
    required this.percentColor,
    required this.dotColor,
    this.alignEnd = false,
    this.valueKey,
    this.percentKey,
  });

  final String label;
  final String value;
  final String unit;
  final String percent;
  final Color percentColor;
  final Color dotColor;
  final bool alignEnd;
  final Key? valueKey;
  final Key? percentKey;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final dot = Container(
      width: 6,
      height: 6,
      decoration: ShapeDecoration(color: dotColor, shape: AppShape.circle),
    );
    final labelText = Text(
      label,
      maxLines: 1,
      style: dashboardTextStyle(
        context,
        size: 9.5,
        height: 1.15,
        weight: FontWeight.w600,
        color: colorScheme.onSurfaceVariant,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: alignEnd ? [labelText, dot] : [dot, labelText],
        ),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: alignEnd
              ? AlignmentDirectional.centerEnd
              : AlignmentDirectional.centerStart,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                key: valueKey,
                maxLines: 1,
                style: dashboardTextStyle(
                  context,
                  size: 15.5,
                  height: 1.1,
                  weight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: colorScheme.onSurface,
                ),
              ),
              if (unit.isNotEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 2),
                  child: Text(
                    unit,
                    maxLines: 1,
                    style: dashboardTextStyle(
                      context,
                      size: 9.5,
                      height: 1.1,
                      weight: FontWeight.w700,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              Text(
                percent,
                key: percentKey,
                maxLines: 1,
                style: dashboardTextStyle(
                  context,
                  size: 10.5,
                  height: 1.1,
                  weight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: percentColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PlanMetric extends StatelessWidget {
  const _PlanMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      decoration: ShapeDecoration(
        color: colorScheme.primary.withValues(alpha: .06),
        shape: AppShape.all(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: dashboardTextStyle(
              context,
              size: 9,
              height: 1.2,
              weight: FontWeight.w600,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dashboardTextStyle(
              context,
              size: 15.5,
              height: 1.15,
              weight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Merged single-row mode card (outbound + proxy)
// ---------------------------------------------------------------------------

class _ModeSettingsCard extends ConsumerWidget {
  const _ModeSettingsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final mode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode),
    );
    final proxyMode = ref.watch(proxyModeSelectionProvider);
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1).clamp(0.8, 1.15);
    return MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: Container(
        decoration: ShapeDecoration(
          color: colors.card,
          shape: AppShape.all(24),
          shadows: DashboardShadows.e1(context),
        ),
        child: Column(
          children: [
            _ModeRow(
              title: '出站模式',
              subtitle: mode == Mode.global ? '全部流量统一通过代理节点发送' : '按规则分流国内外流量',
              onInfo: () => _showOutboundInfo(context, mode == Mode.global),
              options: [
                _ModeOption(
                  label: '规则模式',
                  glyph: AppGlyphs.rules,
                  selected: mode == Mode.rule,
                  onTap: () => _changeMode(ref, Mode.rule),
                ),
                _ModeOption(
                  label: '全局模式',
                  glyph: AppGlyphs.target,
                  selected: mode == Mode.global,
                  onTap: () => _changeMode(ref, Mode.global),
                ),
              ],
            ),
            if (!system.isAndroid) ...[
              Divider(
                height: 1,
                thickness: 1,
                indent: 4,
                endIndent: 4,
                color: colorScheme.outlineVariant.withValues(alpha: .35),
              ),
              _ModeRow(
                title: '代理模式',
                subtitle: proxyMode == ProxyMode.tun
                    ? '虚拟网卡全面接管设备流量'
                    : '跟随系统代理设置',
                onInfo: () => _showProxyModeInfo(context),
                options: [
                  _ModeOption(
                    label: '系统代理',
                    glyph: AppGlyphs.split,
                    selected: proxyMode == ProxyMode.systemProxy,
                    onTap: () => _changeProxyMode(ref, ProxyMode.systemProxy),
                  ),
                  _ModeOption(
                    label: '虚拟网卡',
                    glyph: AppGlyphs.vpn,
                    selected: proxyMode == ProxyMode.tun,
                    onTap: () => _changeProxyMode(ref, ProxyMode.tun),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({
    required this.title,
    required this.subtitle,
    required this.onInfo,
    required this.options,
  });

  final String title;
  final String subtitle;
  final VoidCallback onInfo;
  final List<_ModeOption> options;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SizedBox(
      height: 50,
      child: Padding(
        padding: const EdgeInsets.only(left: 12, right: 8),
        child: Row(
          spacing: 6,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    spacing: 4,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dashboardTextStyle(
                          context,
                          size: 12.5,
                          height: 1.2,
                          weight: FontWeight.w800,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      GestureDetector(
                        onTap: onInfo,
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: GlyphIcon(
                            AppGlyphs.info,
                            size: 12,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: .7,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: dashboardTextStyle(
                      context,
                      size: 9,
                      height: 1.2,
                      weight: FontWeight.w500,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.all(2),
              decoration: ShapeDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: .55,
                ),
                shape: AppShape.all(11),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: options,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeOption extends StatelessWidget {
  const _ModeOption({
    required this.label,
    required this.glyph,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Glyph glyph;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final primary = colorScheme.primary;
    return Material(
      color: selected ? colorScheme.surface : Colors.transparent,
      shape: AppShape.all(10).copyWith(
        side: selected
            ? BorderSide(color: primary.withValues(alpha: .2))
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 68,
          height: 32,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 3,
              children: [
                GlyphIcon(
                  glyph,
                  size: 11,
                  color: selected ? primary : colorScheme.onSurfaceVariant,
                ),
                Text(
                  label,
                  maxLines: 1,
                  style: dashboardTextStyle(
                    context,
                    size: 9.5,
                    height: 1.1,
                    weight: FontWeight.w700,
                    color: selected ? primary : colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum ProxyMode { systemProxy, tun }

final proxyModeSelectionProvider = Provider<ProxyMode>((ref) {
  final tun = ref.watch(
    patchClashConfigProvider.select((state) => state.tun.enable),
  );
  return tun ? ProxyMode.tun : ProxyMode.systemProxy;
});

void _changeMode(WidgetRef ref, Mode mode) {
  if (ref.read(patchClashConfigProvider).mode == mode) return;
  ref.read(setupActionProvider.notifier).changeMode(mode);
}

void _changeProxyMode(WidgetRef ref, ProxyMode mode) {
  final current = ref.read(proxyModeSelectionProvider);
  if (current == mode) return;
  if (mode == ProxyMode.systemProxy) {
    ref
        .read(patchClashConfigProvider.notifier)
        .update(
          (state) => state.copyWith(tun: state.tun.copyWith(enable: false)),
        );
    ref
        .read(networkSettingProvider.notifier)
        .update((state) => state.copyWith(systemProxy: true));
  } else {
    ref
        .read(networkSettingProvider.notifier)
        .update((state) => state.copyWith(systemProxy: false));
    ref
        .read(patchClashConfigProvider.notifier)
        .update(
          (state) => state.copyWith(tun: state.tun.copyWith(enable: true)),
        );
  }
}

Future<void> _showOutboundInfo(BuildContext context, bool global) async {
  await dialogs.showCommonDialog(
    context: context,
    child: Builder(
      builder: (context) => CommonDialog(
        title: global ? '全局模式' : '规则模式',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('我知道了'),
          ),
        ],
        child: Text(
          global
              ? '所有对外访问全部使用vpn节点，确保国外网站和app一定会使用vpn节点进行访问。\n缺点是大概率导致国内网站和app网络异常或无网络。'
              : '使用客户端默认分流规则\n访问国内网站和app时，自动使用国内网络\n访问国外网站和app时，自动使用国外网络\n注意，默认分流规则不保证绝对准确',
          softWrap: true,
        ),
      ),
    ),
  );
}

Future<void> _showProxyModeInfo(BuildContext context) async {
  await dialogs.showCommonDialog(
    context: context,
    child: Builder(
      builder: (context) => CommonDialog(
        title: '代理模式',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('我知道了'),
          ),
        ],
        child: const Text(
          '系统代理\n'
          '让支持代理的软件自动使用代理\n'
          '大多数浏览器和app都支持使用此模式\n'
          '如果某些app无法使用，请切换虚拟网卡\n'
          '\n'
          '虚拟网卡\n'
          '全面接管设备的网络流量，尽可能让更多软件都能使用代理',
          softWrap: true,
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Standalone circular start button
// ---------------------------------------------------------------------------

class _StartControlZone extends StatelessWidget {
  const _StartControlZone();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: const _StartControl(),
      ),
    );
  }
}

class _StartControl extends ConsumerWidget {
  const _StartControl();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final hasProfile = ref.watch(
      profilesProvider.select((state) => state.isNotEmpty),
    );
    final isStart = ref.watch(isStartProvider);
    final suspended = isStart && ref.watch(suspendProvider);
    final busy = ref.watch(
      coreStatusProvider.select((status) => status == CoreStatus.connecting),
    );
    final enabled = hasProfile && !busy;
    final active = isStart && !suspended;
    final fill = !enabled
        ? colors.tone
        : active
        ? colorScheme.primary
        : colorScheme.primary.withValues(alpha: .12);
    final ink = !enabled
        ? colorScheme.onSurfaceVariant
        : active
        ? colorScheme.onPrimary
        : colorScheme.primary;
    final status = !hasProfile
        ? '请先添加配置'
        : suspended
        ? '已暂停'
        : busy
        ? '正在连接…'
        : isStart
        ? '已连接'
        : '未连接';
    void toggle() {
      if (!enabled) return;
      ref.read(commonActionProvider.notifier).toggleRunning();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          enabled: enabled,
          label: isStart ? '暂停连接' : '启动连接',
          child: Container(
            width: 156,
            height: 156,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: colorScheme.primary.withValues(
                          alpha: active ? .28 : .1,
                        ),
                        blurRadius: active ? 30 : 18,
                        offset: const Offset(0, 8),
                      ),
                    ]
                  : null,
            ),
            child: Material(
              color: fill,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              elevation: 0,
              shadowColor: Colors.transparent,
              child: InkWell(
                onTap: enabled ? toggle : null,
                customBorder: const CircleBorder(),
                child: Center(
                  child: busy
                      ? CommonCircleLoading(
                          size: 36,
                          color: colorScheme.primary,
                        )
                      : GlyphIcon(
                          suspended
                              ? AppGlyphs.wifiOff
                              : AppGlyphs.playPause(isStart ? 1 : 0),
                          size: 56,
                          color: ink,
                          fill: 1,
                        ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 7,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: ShapeDecoration(
                color: active ? const Color(0xFF16A34A) : colors.thumb,
                shape: AppShape.circle,
              ),
            ),
            Text(
              status,
              style: dashboardTextStyle(
                context,
                size: 12,
                weight: FontWeight.w700,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (isStart && !suspended)
              Text(
                '· ${getTimeText(ref.watch(runTimeProvider))}',
                style: dashboardTextStyle(
                  context,
                  size: 12,
                  weight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: colorScheme.onSurfaceVariant.withValues(alpha: .75),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Floating node bar + flat node picker
// ---------------------------------------------------------------------------

Group? _mainGroupOf(WidgetRef ref) {
  return mainDedicatedGroup(
    visibleGroups: ref.watch(currentGroupsStateProvider).value,
    allGroups: ref.watch(groupsProvider),
  );
}

class _NodeFloatingBar extends ConsumerStatefulWidget {
  const _NodeFloatingBar();

  @override
  ConsumerState<_NodeFloatingBar> createState() => _NodeFloatingBarState();
}

class _NodeFloatingBarState extends ConsumerState<_NodeFloatingBar> {
  String? _defaultSelectionKey;

  void _applyDefaultSelection(Group? group, Profile? profile) {
    if (group == null ||
        profile == null ||
        group.type != GroupType.Selector ||
        profile.selectedMap.containsKey(group.name) ||
        !group.all.any((proxy) => proxy.name == '故障转移')) {
      return;
    }
    final key = '${profile.id}:${group.name}';
    if (_defaultSelectionKey == key) return;
    _defaultSelectionKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final latestProfile = ref.read(currentProfileProvider);
      if (latestProfile == null ||
          latestProfile.id != profile.id ||
          latestProfile.selectedMap.containsKey(group.name)) {
        return;
      }
      final latestGroup = ref.read(groupsProvider).getGroup(group.name);
      if (latestGroup == null ||
          latestGroup.type != GroupType.Selector ||
          !latestGroup.all.any((proxy) => proxy.name == '故障转移')) {
        return;
      }
      ref
          .read(proxiesActionProvider.notifier)
          .changeProxyDebounce(group.name, '故障转移');
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final group = _mainGroupOf(ref);
    final profile = ref.watch(currentProfileProvider);
    _applyDefaultSelection(group, profile);
    final hasGroup = group != null && group.all.isNotEmpty;
    final directName = group == null
        ? null
        : ref.watch(selectedProxyNameProvider(group.name));
    final resolved = group == null
        ? null
        : ref.watch(realSelectedProxyStateProvider(group.name));
    final delay = group == null
        ? null
        : ref.watch(
            delayProvider(proxyName: group.name, testUrl: group.testUrl),
          );
    final phase = group == null
        ? null
        : ref.watch(
            delayTestPhaseProvider(
              proxyName: group.name,
              testUrl: group.testUrl,
            ),
          );
    final isStart = ref.watch(isStartProvider);
    final suspended = isStart && ref.watch(suspendProvider);
    final connected = isStart && !suspended;
    final displayNode = resolved?.proxyName.isNotEmpty == true
        ? resolved!.proxyName
        : (directName ?? '暂无可用节点');
    final eyebrow = group == null
        ? '当前节点'
        : directName != null &&
              directName.isNotEmpty &&
              directName != displayNode
        ? '当前节点 · $directName'
        : '当前节点';
    final primary = colorScheme.primary;
    final shape = AppShape.full.copyWith(
      side: BorderSide(color: primary.withValues(alpha: .5), width: 1.2),
    );
    final barColor = Color.alphaBlend(
      primary.withValues(alpha: .06),
      colors.card,
    );
    return Semantics(
      key: const ValueKey('node-floating-bar'),
      button: hasGroup,
      label: '当前节点 $displayNode，点击切换节点',
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          shadows: [
            BoxShadow(
              color: Colors.black.withValues(alpha: .20),
              blurRadius: 24,
              offset: const Offset(0, 9),
            ),
            BoxShadow(
              color: primary.withValues(alpha: .16),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: barColor,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          elevation: 0,
          child: InkWell(
            onTap: hasGroup ? () => _showNodePicker(context, ref, group) : null,
            customBorder: shape,
            child: SizedBox(
              height: 60,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(9, 0, 10, 0),
                child: Row(
                  spacing: 9,
                  children: [
                    _RegionBadge(name: displayNode, connected: connected),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            eyebrow,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: dashboardTextStyle(
                              context,
                              size: 9,
                              height: 1.2,
                              weight: FontWeight.w600,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            displayNode,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: dashboardTextStyle(
                              context,
                              size: 13,
                              height: 1.2,
                              weight: FontWeight.w800,
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _LatencyBadge(delay: delay, testing: phase != null),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 4,
                      ),
                      decoration: ShapeDecoration(
                        color: primary.withValues(alpha: .13),
                        shape: AppShape.full,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 2,
                        children: [
                          Text(
                            '切换',
                            style: dashboardTextStyle(
                              context,
                              size: 9,
                              height: 1.1,
                              weight: FontWeight.w700,
                              color: primary,
                            ),
                          ),
                          GlyphIcon(
                            AppGlyphs.chevronUp,
                            size: 12,
                            color: primary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RegionBadge extends StatelessWidget {
  const _RegionBadge({required this.name, required this.connected});

  final String name;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final primary = colorScheme.primary;
    final code = _regionCode(name);
    return SizedBox(
      width: 38,
      height: 38,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: ShapeDecoration(
              color: primary.withValues(alpha: .1),
              shape: AppShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              code,
              style: dashboardTextStyle(
                context,
                size: code.length > 1 ? 10.5 : 14,
                weight: FontWeight.w800,
                color: primary,
              ),
            ),
          ),
          PositionedDirectional(
            end: -1,
            bottom: -1,
            child: Container(
              width: 12,
              height: 12,
              decoration: ShapeDecoration(
                color: connected
                    ? const Color(0xFF16A34A)
                    : colorScheme.outline,
                shape: CircleBorder(
                  side: BorderSide(color: colorScheme.surface, width: 2),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LatencyBadge extends StatelessWidget {
  const _LatencyBadge({required this.delay, required this.testing});

  final int? delay;
  final bool testing;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final palette = delay == null ? null : _latencyPalette(delay!);
    final (text, fg, bg) = testing
        ? ('测速中', const Color(0xFFB45309), const Color(0xFFFEF0C7))
        : delay == null
        ? (
            '—',
            colorScheme.onSurfaceVariant,
            colorScheme.surfaceContainerHighest.withValues(alpha: .7),
          )
        : (
            delay! < 0 ? '超时' : '$delay ms',
            palette!.foreground,
            palette.background,
          );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: ShapeDecoration(color: bg, shape: AppShape.full),
      child: Text(
        text,
        maxLines: 1,
        style: dashboardTextStyle(
          context,
          size: 10,
          height: 1.1,
          weight: FontWeight.w800,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: fg,
        ),
      ),
    );
  }
}

Future<void> _showNodePicker(BuildContext context, WidgetRef ref, Group group) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: .34),
    builder: (_) => _NodePickerSheet(groupName: group.name),
  );
}

class _NodePickerSheet extends ConsumerStatefulWidget {
  const _NodePickerSheet({required this.groupName});

  final String groupName;

  @override
  ConsumerState<_NodePickerSheet> createState() => _NodePickerSheetState();
}

class _NodePickerSheetState extends ConsumerState<_NodePickerSheet> {
  final _search = TextEditingController();
  var _query = '';
  var _updatingNodes = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refreshNodes() async {
    if (_updatingNodes) return;
    final profile = ref.read(currentProfileProvider);
    if (profile == null) return;
    setState(() => _updatingNodes = true);
    try {
      if (profile.type == ProfileType.url) {
        await globalState.loadingRun(() async {
          await ref
              .read(profilesActionProvider.notifier)
              .updateProfile(profile, showLoading: true);
          debouncer.cancel(FunctionTag.applyProfile);
          await ref
              .read(setupActionProvider.notifier)
              .applyProfile(force: true, silence: true);
        }, tag: LoadingTag.profiles);
      } else {
        await ref.read(proxiesActionProvider.notifier).updateGroups();
      }
    } finally {
      if (mounted) setState(() => _updatingNodes = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final group = ref.watch(
      groupsProvider.select((groups) => groups.getGroup(widget.groupName)),
    );
    if (group == null) return const SizedBox.shrink();
    final selectedName = ref.watch(selectedProxyNameProvider(group.name));
    final resolved = ref.watch(realSelectedProxyStateProvider(group.name));
    final currentLabel = resolved.proxyName.isEmpty
        ? (selectedName ?? '未选择')
        : selectedName != null &&
              selectedName.isNotEmpty &&
              selectedName != resolved.proxyName
        ? '$selectedName · ${resolved.proxyName}'
        : resolved.proxyName;
    final testing = ref.watch(
      delayTestingGroupsProvider.select((set) => set.contains(group.name)),
    );
    final globalMode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode == Mode.global),
    );
    final entries = dedicatedSelectableProxies(group, globalMode: globalMode);
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? entries
        : entries
              .where((proxy) => proxy.name.toLowerCase().contains(query))
              .toList();
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final sheetHeight = math.min(
      MediaQuery.sizeOf(context).height * .78,
      660.0,
    );
    final primary = colorScheme.primary;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Container(
        height: sheetHeight,
        decoration: ShapeDecoration(
          color: DashboardColors.of(context).page,
          shape: AppShape.vertical(top: 30),
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 38,
              height: 4,
              decoration: ShapeDecoration(
                color: colorScheme.outlineVariant,
                shape: AppShape.full,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '选择节点',
                          style: AppTextStyle.title2.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '当前：$currentLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dashboardTextStyle(
                            context,
                            size: 10,
                            weight: FontWeight.w600,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _SheetRoundButton(
                    key: const ValueKey('node-picker-test'),
                    tooltip: '测速',
                    onTap: testing || _updatingNodes
                        ? null
                        : () => ref
                              .read(proxiesActionProvider.notifier)
                              .delayTestGroupProxies(
                                group.name,
                                entries,
                                startInterval: const Duration(
                                  milliseconds: 100,
                                ),
                              ),
                    child: testing
                        ? CommonCircleLoading(size: 18, color: primary)
                        : GlyphIcon(
                            AppGlyphs.bolt,
                            size: 22,
                            color: colorScheme.onSurfaceVariant,
                          ),
                  ),
                  const SizedBox(width: 8),
                  _SheetRoundButton(
                    key: const ValueKey('node-picker-refresh'),
                    tooltip: '更新节点',
                    onTap: _updatingNodes || testing ? null : _refreshNodes,
                    child: _updatingNodes
                        ? CommonCircleLoading(size: 18, color: primary)
                        : GlyphIcon(
                            AppGlyphs.refresh,
                            size: 22,
                            color: colorScheme.onSurfaceVariant,
                          ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 0),
              child: TextField(
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
                style: dashboardTextStyle(context, size: 12),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索节点名称或地区',
                  hintStyle: dashboardTextStyle(
                    context,
                    size: 11.5,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: .75),
                  ),
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(11),
                    child: GlyphIcon(
                      AppGlyphs.search,
                      size: 15,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  prefixIconConstraints: const BoxConstraints(),
                  filled: true,
                  fillColor: colorScheme.surfaceContainerHighest.withValues(
                    alpha: .45,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        '暂无匹配节点',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 3),
                      itemBuilder: (context, index) {
                        final proxy = filtered[index];
                        return _NodeRow(
                          group: group,
                          proxy: proxy,
                          selected:
                              selectedName == proxy.name ||
                              (selectedName == null && index == 0),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 9,
                ),
                decoration: ShapeDecoration(
                  color: primary.withValues(alpha: .07),
                  shape: AppShape.all(14),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '点击节点立即切换并收起',
                        style: dashboardTextStyle(
                          context,
                          size: 10,
                          weight: FontWeight.w600,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Text(
                      '${filtered.length} 个节点',
                      style: dashboardTextStyle(
                        context,
                        size: 10,
                        weight: FontWeight.w700,
                        color: primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetRoundButton extends StatelessWidget {
  const _SheetRoundButton({
    super.key,
    required this.child,
    required this.onTap,
    required this.tooltip,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: .6),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox.square(dimension: 42, child: Center(child: child)),
        ),
      ),
    );
  }
}

class _NodeRow extends ConsumerWidget {
  const _NodeRow({
    required this.group,
    required this.proxy,
    required this.selected,
  });

  final Group group;
  final Proxy proxy;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final primary = colorScheme.primary;
    final isGroup = GroupType.values.any((type) => type.name == proxy.type);
    final resolvedName = isGroup
        ? ref.watch(
            realSelectedProxyStateProvider(
              proxy.name,
            ).select((state) => state.proxyName),
          )
        : proxy.name;
    final delay = ref.watch(
      delayProvider(proxyName: proxy.name, testUrl: group.testUrl),
    );
    final phase = ref.watch(
      delayTestPhaseProvider(proxyName: proxy.name, testUrl: group.testUrl),
    );
    final subtitle = isGroup
        ? '当前：${resolvedName.isEmpty ? proxy.type : resolvedName}'
        : _nodeSubtitle(proxy);
    final (latencyText, latencyColor) = _latencyText(delay, phase != null);
    return Material(
      color: selected
          ? primary.withValues(alpha: .1)
          : (isGroup
                ? colorScheme.surfaceContainerHighest.withValues(alpha: .28)
                : colorScheme.surface),
      shape: AppShape.all(14).copyWith(
        side: selected
            ? BorderSide(color: primary.withValues(alpha: .35), width: 1.2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          selectGroupProxy(
            ref,
            groupName: group.name,
            groupType: group.type,
            proxyName: proxy.name,
          );
          Navigator.of(context).pop();
        },
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: Row(
              spacing: 9,
              children: [
                _NodeFlag(name: proxy.name, isGroup: isGroup),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        proxy.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dashboardTextStyle(
                          context,
                          size: 12,
                          height: 1.2,
                          weight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dashboardTextStyle(
                          context,
                          size: 9,
                          height: 1.2,
                          weight: FontWeight.w500,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  latencyText,
                  style: dashboardTextStyle(
                    context,
                    size: 10,
                    weight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: latencyColor,
                  ),
                ),
                if (selected)
                  Container(
                    width: 18,
                    height: 18,
                    decoration: ShapeDecoration(
                      color: primary,
                      shape: AppShape.circle,
                    ),
                    child: Center(
                      child: GlyphIcon(
                        AppGlyphs.check,
                        size: 10,
                        color: colorScheme.onPrimary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NodeFlag extends StatelessWidget {
  const _NodeFlag({required this.name, required this.isGroup});

  final String name;
  final bool isGroup;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final primary = colorScheme.primary;
    final code = isGroup ? (name == '故障转移' ? 'F' : 'A') : _regionCode(name);
    final (fg, bg) = isGroup
        ? (name == '故障转移'
              ? (const Color(0xFF15803D), const Color(0xFFE4F7EA))
              : (primary, primary.withValues(alpha: .12)))
        : _regionColors(code, colorScheme);
    return Container(
      width: 28,
      height: 28,
      decoration: ShapeDecoration(color: bg, shape: AppShape.all(10)),
      alignment: Alignment.center,
      child: Text(
        code,
        style: dashboardTextStyle(
          context,
          size: 9,
          weight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}

String _nodeSubtitle(Proxy proxy) {
  final type = proxy.type.trim();
  if (type.isEmpty || type.toLowerCase() == 'shadowsocks') return '节点';
  return type;
}

({Color foreground, Color background}) _latencyPalette(int delay) {
  if (delay < 0) {
    return (
      foreground: const Color(0xFFB42318),
      background: const Color(0xFFFEE4E2),
    );
  }
  if (delay <= 400) {
    return (
      foreground: const Color(0xFF15803D),
      background: const Color(0xFFE3F8E9),
    );
  }
  if (delay <= 900) {
    return (
      foreground: const Color(0xFFB45309),
      background: const Color(0xFFFEF0C7),
    );
  }
  return (
    foreground: const Color(0xFFC2410C),
    background: const Color(0xFFFFEDD5),
  );
}

(String, Color) _latencyText(int? delay, bool testing) {
  if (testing) return ('测速中', const Color(0xFFB45309));
  if (delay == null) return ('', const Color(0xFF94A3B8));
  final palette = _latencyPalette(delay);
  return (delay < 0 ? '超时' : '$delay ms', palette.foreground);
}

String _regionCode(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  const mapping = <String, String>{
    '香港': 'HK',
    '澳门': 'MO',
    '台湾': 'TW',
    '日本': 'JP',
    '韩国': 'KR',
    '新加坡': 'SG',
    '美国': 'US',
    '英国': 'UK',
    '德国': 'DE',
    '法国': 'FR',
    '荷兰': 'NL',
    '加拿大': 'CA',
    '澳大利亚': 'AU',
    '印度': 'IN',
    '俄罗斯': 'RU',
    '土耳其': 'TR',
    '巴西': 'BR',
    '阿根廷': 'AR',
    '马来西亚': 'MY',
    '泰国': 'TH',
    '越南': 'VN',
    '菲律宾': 'PH',
    '印度尼西亚': 'ID',
    '波兰': 'PL',
    '瑞典': 'SE',
    '瑞士': 'CH',
    '芬兰': 'FI',
    '挪威': 'NO',
    '意大利': 'IT',
    '西班牙': 'ES',
    '阿联酋': 'AE',
    '以色列': 'IL',
    '南非': 'ZA',
    '乌克兰': 'UA',
    '爱尔兰': 'IE',
    '奥地利': 'AT',
    '丹麦': 'DK',
    '比利时': 'BE',
  };
  for (final entry in mapping.entries) {
    if (trimmed.contains(entry.key)) return entry.value;
  }
  final ascii = RegExp(r'[A-Za-z]{2}').firstMatch(trimmed);
  if (ascii != null) return ascii.group(0)!.toUpperCase();
  if (trimmed.contains('自动')) return 'A';
  if (trimmed.contains('故障')) return 'F';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

(Color, Color) _regionColors(String code, ColorScheme scheme) {
  if (code == 'HK' || code == 'TW' || code == 'MO') {
    return (const Color(0xFFBE123C), const Color(0xFFFFE4E8));
  }
  if (code == 'JP' || code == 'KR') {
    return (const Color(0xFFBE185D), const Color(0xFFFDE8EF));
  }
  if (code == 'SG' || code == 'MY' || code == 'TH' || code == 'VN') {
    return (const Color(0xFF0369A1), const Color(0xFFE0F2FE));
  }
  if (code == 'US' || code == 'CA') {
    return (const Color(0xFF4338CA), const Color(0xFFE0E7FF));
  }
  if (code == 'UK' || code == 'GB' || code == 'DE' || code == 'FR') {
    return (const Color(0xFF6D28D9), const Color(0xFFEDE9FE));
  }
  return (scheme.primary, scheme.primary.withValues(alpha: .1));
}
