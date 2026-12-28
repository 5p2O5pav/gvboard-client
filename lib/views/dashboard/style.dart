import 'package:gvboard/common/common.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

class DashboardColors {
  const DashboardColors._({
    required this.page,
    required this.card,
    required this.tone,
    required this.tone2,
    required this.track,
    required this.thumb,
    required this.series2,
    required this.ok,
    required this.okContainer,
    required this.onOkContainer,
    required this.warn,
    required this.warnContainer,
    required this.onWarnContainer,
  });

  factory DashboardColors.of(BuildContext context) {
    final colorScheme = context.colorScheme;
    final card = SurfaceLevel.card.colorOf(colorScheme);
    return DashboardColors._(
      page: SurfaceLevel.page.colorOf(colorScheme),
      card: card,
      tone: SurfaceLevel.block.colorOf(colorScheme),
      tone2: SurfaceLevel.inset.colorOf(colorScheme),
      track: colorScheme.surfaceContainerHighest,
      thumb: colorScheme.outline,
      series2: Color.alphaBlend(
        colorScheme.primary.withValues(alpha: 0.45),
        card,
      ),
      ok: colorScheme.success,
      okContainer: colorScheme.successContainer,
      onOkContainer: colorScheme.onSuccessContainer,
      warn: colorScheme.warning,
      warnContainer: colorScheme.warningContainer,
      onWarnContainer: colorScheme.onWarningContainer,
    );
  }

  final Color page;
  final Color card;

  final Color tone;

  final Color tone2;
  final Color track;
  final Color thumb;
  final Color series2;
  final Color ok;
  final Color okContainer;
  final Color onOkContainer;
  final Color warn;
  final Color warnContainer;
  final Color onWarnContainer;
}

/// 状态徽章、用量与地区标识的语义配色：明暗各一套 (前景, 背景)。
/// 浅色沿用设计稿原值；深色用同色相的浅前景配深底，保证对比可读。
abstract final class DashboardStatusColors {
  static (Color foreground, Color background) _of(
    BuildContext context, {
    required Color lightFg,
    required Color lightBg,
    required Color darkFg,
    required Color darkBg,
  }) => switch (context.colorScheme.brightness) {
    Brightness.light => (lightFg, lightBg),
    Brightness.dark => (darkFg, darkBg),
  };

  static Color _fg(
    BuildContext context, {
    required Color light,
    required Color dark,
  }) => context.colorScheme.brightness == Brightness.dark ? dark : light;

  /// 过期/停用/超时/高用量。
  static (Color, Color) danger(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFFB42318),
    lightBg: const Color(0xFFFEE4E2),
    darkFg: const Color(0xFFFCA5A5),
    darkBg: const Color(0xFF3F1D20),
  );

  /// 即将到期/测速中/中等用量。
  static (Color, Color) warning(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFFB45309),
    lightBg: const Color(0xFFFEF0C7),
    darkFg: const Color(0xFFF5C169),
    darkBg: const Color(0xFF3B2A10),
  );

  /// 高延迟（比 warning 更严重一档）。
  static (Color, Color) deepWarning(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFFC2410C),
    lightBg: const Color(0xFFFFEDD5),
    darkFg: const Color(0xFFF7B58C),
    darkBg: const Color(0xFF3B2412),
  );

  /// 生效/正常。
  static (Color, Color) success(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFF167A3D),
    lightBg: const Color(0xFFDEF7E7),
    darkFg: const Color(0xFF9BD9B0),
    darkBg: const Color(0xFF12291C),
  );

  /// 节点栏“故障转移”徽章（浅色与 [success] 略有差异，单独成对保留原值）。
  static (Color, Color) green(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFF15803D),
    lightBg: const Color(0xFFE4F7EA),
    darkFg: const Color(0xFF9BD9B0),
    darkBg: const Color(0xFF12291C),
  );

  /// 低延迟（≤400ms；浅色与 [success]/[green] 均略有差异，保留原值）。
  static (Color, Color) latencyOk(BuildContext context) => _of(
    context,
    lightFg: const Color(0xFF15803D),
    lightBg: const Color(0xFFE3F8E9),
    darkFg: const Color(0xFF9BD9B0),
    darkBg: const Color(0xFF12291C),
  );

  /// 仅需前景的强调色：用量进度与连接状态点。
  static Color usageHigh(BuildContext context) => _fg(
    context,
    light: const Color(0xFFDC2626),
    dark: const Color(0xFFFCA5A5),
  );

  static Color usageMid(BuildContext context) => _fg(
    context,
    light: const Color(0xFFD97706),
    dark: const Color(0xFFF5C169),
  );

  static Color usageOk(BuildContext context) => _fg(
    context,
    light: const Color(0xFF16A34A),
    dark: const Color(0xFF9BD9B0),
  );
}

/// 节点列表的地区色块：明暗各一套。
abstract final class DashboardRegionColors {
  static (Color, Color) rose(ColorScheme scheme) => _of(
    scheme,
    lightFg: const Color(0xFFBE123C),
    lightBg: const Color(0xFFFFE4E8),
    darkFg: const Color(0xFFFDA4AF),
    darkBg: const Color(0xFF3B1220),
  );

  static (Color, Color) pink(ColorScheme scheme) => _of(
    scheme,
    lightFg: const Color(0xFFBE185D),
    lightBg: const Color(0xFFFDE8EF),
    darkFg: const Color(0xFFF9A8D4),
    darkBg: const Color(0xFF3A1123),
  );

  static (Color, Color) sky(ColorScheme scheme) => _of(
    scheme,
    lightFg: const Color(0xFF0369A1),
    lightBg: const Color(0xFFE0F2FE),
    darkFg: const Color(0xFF7DD3FC),
    darkBg: const Color(0xFF0C2A3D),
  );

  static (Color, Color) indigo(ColorScheme scheme) => _of(
    scheme,
    lightFg: const Color(0xFF4338CA),
    lightBg: const Color(0xFFE0E7FF),
    darkFg: const Color(0xFFA5B4FC),
    darkBg: const Color(0xFF1E2258),
  );

  static (Color, Color) purple(ColorScheme scheme) => _of(
    scheme,
    lightFg: const Color(0xFF6D28D9),
    lightBg: const Color(0xFFEDE9FE),
    darkFg: const Color(0xFFC4B5FD),
    darkBg: const Color(0xFF2A1E52),
  );

  static (Color foreground, Color background) _of(
    ColorScheme scheme, {
    required Color lightFg,
    required Color lightBg,
    required Color darkFg,
    required Color darkBg,
  }) => switch (scheme.brightness) {
    Brightness.light => (lightFg, lightBg),
    Brightness.dark => (darkFg, darkBg),
  };
}

/// Values are the design's CSS shadows. A CSS blur is twice its sigma while
/// Flutter turns a blur radius r into a sigma of 0.577 r + 0.5, so each one
/// goes through [_blur] or it renders a third heavier.
abstract final class DashboardShadows {
  static List<BoxShadow> e1(BuildContext context) =>
      context.colorScheme.brightness == Brightness.dark ? _e1Dark : _e1Light;

  static List<BoxShadow> e2(BuildContext context) =>
      context.colorScheme.brightness == Brightness.dark ? _e2Dark : _e2Light;

  static BoxShadow _shadow(
    int alpha,
    double y,
    double cssBlur, [
    double spread = 0,
  ]) => BoxShadow(
    color: Color.fromARGB(alpha, 0, 0, 0),
    offset: Offset(0, y),
    blurRadius: _blur(cssBlur),
    spreadRadius: spread,
  );

  static double _blur(double cssBlur) =>
      cssBlur <= 1 ? 0 : (cssBlur / 2 - 0.5) / 0.57735;

  static final _e1Light = [
    _shadow(0x0D, 0.5, 1),
    _shadow(0x0A, 2, 6),
    _shadow(0x17, 12, 32, -6),
  ];

  static final _e1Dark = [_shadow(0x80, 1, 2), _shadow(0x8C, 10, 28, -6)];

  static final _e2Light = [
    _shadow(0x0F, 1, 3),
    _shadow(0x14, 10, 24),
    _shadow(0x38, 32, 64, -12),
  ];

  static final _e2Dark = [_shadow(0x80, 2, 6), _shadow(0xB3, 32, 64, -12)];
}

/// Off the [AppCorner] scale: a dashboard card is taller than any other
/// surface in the app and keeps a larger corner than a sheet.
abstract final class DashboardCorner {
  static const desktopCard = 32.0;
  static const mobileCard = 34.0;
  static const block = 20.0;
  static const mobileBlock = 22.0;
  static const tab = 16.0;
  static const tableHeader = 12.0;
  static const badge = 14.0;
}

final _groupedFormat = NumberFormat.decimalPattern('en');

/// Grouped digits, as the design shows them, until they outgrow a third of a
/// phone's width.
String dashboardCount(int count) =>
    count < 100000 ? _groupedFormat.format(count) : count.compact;

String dashboardTraffic(num bytes) {
  final show = bytes.traffic;
  return '${show.value} ${show.unit}';
}

/// The dashboard's text roles; every figure reads in tabular digits.
abstract final class DashboardText {
  static TextStyle cardTitle(BuildContext context) => AppTextStyle.footnote
      .of(context, emphasized: true)
      .copyWith(color: context.colorScheme.onSurfaceVariant);

  static TextStyle mobileCardTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);

  static TextStyle label(BuildContext context, {Color? color}) => AppTextStyle
      .caption1
      .of(context)
      .toTabular
      .copyWith(color: color ?? context.colorScheme.onSurfaceVariant);

  static TextStyle figure(
    BuildContext context,
    AppTextStyle style, {
    Color? color,
  }) => style
      .of(context, emphasized: true)
      .toTabular
      .copyWith(color: color, letterSpacing: -0.02 * style.size);

  static TextStyle unit(
    BuildContext context, [
    AppTextStyle style = AppTextStyle.subheadline,
  ]) => style
      .of(context, emphasized: true)
      .copyWith(color: context.colorScheme.onSurfaceVariant);

  static TextStyle rowTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);
}
