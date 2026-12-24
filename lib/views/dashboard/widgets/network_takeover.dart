import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_new_shapes/material_new_shapes.dart';
import 'package:material_ui/material_ui.dart';

import 'card.dart';

typedef _RowMetrics = ({
  EdgeInsets padding,
  double titleStart,
  double radius,
  double icon,
  bool subtitle,
});

/// A tile's icon and switch sit as far in from its ends as from its edges, so
/// a full pill keeps both concentric with its corners. Without the icon, the
/// title lines up with the content of the cards above and below.
_RowMetrics _tileMetricsOf(DashboardDensity density) => density.isCompact
    ? (
        padding: const EdgeInsets.fromLTRB(10, 0, 12, 0),
        titleStart: dashboardCardPadding(density).left,
        radius: dashboardCardRadius(density),
        icon: 36,
        subtitle: false,
      )
    : (
        padding: const EdgeInsets.fromLTRB(12, 0, 16, 0),
        titleStart: dashboardCardPadding(density).left,
        radius: dashboardCardRadius(density),
        icon: 40,
        subtitle: true,
      );

enum ProxyMode { systemProxy, tun }

Glyph _glyphOf(ProxyMode mode) => switch (mode) {
  ProxyMode.systemProxy => AppGlyphs.shuffle,
  ProxyMode.tun => AppGlyphs.vpn,
};

String _labelOf(BuildContext context, ProxyMode mode) => switch (mode) {
  ProxyMode.systemProxy => context.appLocalizations.systemProxy,
  ProxyMode.tun => context.appLocalizations.tun,
};

ProxyMode _selectedMode(WidgetRef ref) {
  // Watching both settings keeps each provider alive while the card is shown,
  // so writing the other one does not vanish with its auto-dispose.
  final systemProxy = ref.watch(
    networkSettingProvider.select((state) => state.systemProxy),
  );
  final tun = ref.watch(
    patchClashConfigProvider.select((state) => state.tun.enable),
  );
  return switch ((systemProxy, tun)) {
    (_, true) => ProxyMode.tun,
    _ => ProxyMode.systemProxy,
  };
}

/// The two takeover methods are exclusive: one is always selected, so the
/// client cannot end up looking disconnected because both were turned off.
void _changeProxyMode(WidgetRef ref, ProxyMode mode) {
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

Future<void> _showProxyModeInfo(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.appLocalizations.proxyMode),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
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
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('我知道了'),
        ),
      ],
    ),
  );
}

class _ProxyModeInfoButton extends StatelessWidget {
  const _ProxyModeInfoButton();

  @override
  Widget build(BuildContext context) => DashboardIconButton(
    glyph: AppGlyphs.info,
    tooltip: '代理模式说明',
    onPressed: () => _showProxyModeInfo(context),
  );
}

class ProxyModeCard extends ConsumerWidget {
  const ProxyModeCard({super.key});

  static const _outer = 26.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = _selectedMode(ref);
    final tone = DashboardColors.of(context).tone;
    final style = AppTextStyle.footnote.of(context, emphasized: true);
    return DashboardCard(
      semanticLabel: context.appLocalizations.proxyMode,
      child: Column(
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.shuffle,
            title: context.appLocalizations.proxyMode,
            leading: const [_ProxyModeInfoButton()],
          ),
          const SizedBox(height: 12),
          DashboardConnectedGroup(
            children: [
              for (final (index, item) in ProxyMode.values.indexed)
                Expanded(
                  child: DashboardConnectedButton(
                    selected: item == selected,
                    first: index == 0,
                    last: index == ProxyMode.values.length - 1,
                    outer: _outer,
                    inner: 12,
                    background: tone,
                    semanticLabel: _labelOf(context, item),
                    onTap: () => _changeProxyMode(ref, item),
                    builder: (foreground) => SizedBox(
                      height: 52,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 2,
                        children: [
                          GlyphIcon(
                            _glyphOf(item),
                            size: 18,
                            color: foreground,
                          ),
                          Text(
                            _labelOf(context, item),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: style.copyWith(color: foreground),
                          ),
                        ],
                      ),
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

/// The desktop control row's proxy switch, matching the outbound mode bar.
class ProxyModeBar extends ConsumerWidget {
  const ProxyModeBar({super.key});

  static const _inset = 8.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = DashboardDensityScope.of(context);
    final selected = _selectedMode(ref);
    final appLocalizations = context.appLocalizations;
    final outer = dashboardCardRadius(density) - _inset;
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    return DashboardCard(
      semanticLabel: appLocalizations.proxyMode,
      padding: EdgeInsetsDirectional.fromSTEB(
        dashboardCardPadding(density).left,
        _inset,
        _inset,
        _inset,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: 16,
          children: [
            GlyphIcon(
              AppGlyphs.shuffle,
              size: 18,
              color: context.colorScheme.onSurfaceVariant,
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth / 4),
              child: Text(
                appLocalizations.proxyMode,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DashboardText.cardTitle(context),
              ),
            ),
            const _ProxyModeInfoButton(),
            Expanded(
              child: DashboardConnectedGroup(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, item) in ProxyMode.values.indexed)
                    Expanded(
                      child: DashboardConnectedButton(
                        selected: item == selected,
                        first: index == 0,
                        last: index == ProxyMode.values.length - 1,
                        outer: outer,
                        inner: 10,
                        background: DashboardColors.of(context).tone,
                        semanticLabel: _labelOf(context, item),
                        onTap: () => _changeProxyMode(ref, item),
                        builder: (foreground) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 6,
                          children: [
                            GlyphIcon(
                              _glyphOf(item),
                              size: 18,
                              color: foreground,
                            ),
                            Flexible(
                              child: Text(
                                _labelOf(context, item),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: style.copyWith(color: foreground),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _setVpn(WidgetRef ref, bool value) => ref
    .read(vpnSettingProvider.notifier)
    .update((state) => state.copyWith(enable: value));

/// The VPN switch in the grid's control row, in place of the takeover tiles.
class VpnTile extends ConsumerWidget {
  const VpnTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final metrics = _tileMetricsOf(DashboardDensityScope.of(context));
    final enabled = ref.watch(
      vpnSettingProvider.select((state) => state.enable),
    );
    return DashboardCard(
      padding: EdgeInsets.zero,
      child: DashboardSwitchRow(
        glyph: AppGlyphs.vpn,
        title: 'VPN',
        subtitle: metrics.subtitle
            ? enabled
                  ? appLocalizations.enabled
                  : appLocalizations.disabled
            : null,
        value: enabled,
        iconSize: metrics.icon,
        padding: metrics.padding,
        radius: metrics.radius,
        color: Colors.transparent,
        onTap: () => _setVpn(ref, !enabled),
        onChanged: (value) => _setVpn(ref, value),
      ),
    );
  }
}

class VpnCard extends ConsumerWidget {
  const VpnCard({super.key});

  static const _iconSize = 48.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final enabled = ref.watch(
      vpnSettingProvider.select((state) => state.enable),
    );
    void change(bool value) => _setVpn(ref, value);
    return DashboardCard(
      semanticLabel: 'VPN',
      padding: dashboardCardPadding(
        DashboardDensityScope.of(context),
      ).copyWith(top: 16, bottom: 16),
      onTap: () => change(!enabled),
      child: Row(
        spacing: 14,
        children: [
          ShapeBadge(
            shape: enabled
                ? MaterialShapes.cookie6Sided
                : MaterialShapes.circle,
            color: enabled ? colorScheme.primary : colors.tone,
            size: _iconSize,
            child: GlyphIcon(
              AppGlyphs.vpn,
              size: 22,
              color: enabled
                  ? colorScheme.onPrimary
                  : colorScheme.onSurfaceVariant,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'VPN',
                  style: AppTextStyle.callout.of(context, emphasized: true),
                ),
                Text(
                  enabled
                      ? appLocalizations.enabled
                      : appLocalizations.disabled,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          DashboardSwitch(
            value: enabled,
            semanticLabel: 'VPN',
            onChanged: change,
          ),
        ],
      ),
    );
  }
}
