import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common/constant.dart';
import '../account/account.dart';
import '../common/package.dart';
import '../common/l10n_labels.dart';
import '../gvboard/gvboard.dart';
import '../l10n/l10n.dart';
import '../oss/oss.dart';
import 'internal_browser.dart';
import '../state.dart';
import '../ui/icons/icons.dart';
import '../ui/ui.dart';
import '../providers/providers.dart';

enum _AuthMode { login, register, reset }

typedef AuthSettings = ({
  List<String> suffixes,
  bool emailCode,
  bool inviteRequired,
  bool closed,
  String captchaKey,
});

typedef AuthSettingsLoader = Future<AuthSettings> Function(OssConfig config);

Future<AuthSettings> _loadAuthSettings(OssConfig config) =>
    GvboardApi(config).registrationOptions();

class AuthGate extends ConsumerWidget {
  const AuthGate({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.read(accountProvider);
    return ValueListenableBuilder<AccountState>(
      valueListenable: account,
      builder: (context, state, _) {
        if (state.isReady) {
          return Stack(
            children: [
              child,
              PositionedDirectional(
                top: 0,
                start: 12,
                end: 12,
                child: _UpdateBanner(config: state.oss),
              ),
              if (state.isOffline)
                const PositionedDirectional(
                  top: 8,
                  start: 12,
                  end: 12,
                  child: _OfflineBanner(),
                ),
            ],
          );
        }
        return AuthPage(state: state);
      },
    );
  }
}

class _UpdateBanner extends StatelessWidget {
  const _UpdateBanner({required this.config});

  final OssConfig? config;

  @override
  Widget build(BuildContext context) {
    final update = config?.clientUpdate;
    if (update == null ||
        update.latestVersion.isEmpty ||
        update.updateUrl.isEmpty) {
      return const SizedBox.shrink();
    }
    if (compareVersions(
          globalState.packageInfo.version,
          update.latestVersion,
        ) >=
        0) {
      return const SizedBox.shrink();
    }
    return MaterialBanner(
      content: Text('发现新版本 ${update.latestVersion}'),
      leading: const GlyphIcon(AppGlyphs.refresh),
      actions: [
        TextButton(
          onPressed: () => launchUrl(
            Uri.parse(update.updateUrl),
            mode: LaunchMode.externalApplication,
          ),
          child: const Text('打开更新地址'),
        ),
      ],
    );
  }
}

class _OfflineBanner extends StatefulWidget {
  const _OfflineBanner();

  @override
  State<_OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<_OfflineBanner> {
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return const MaterialBanner(
      content: Text('当前无法连接服务器，已进入离线模式。当前显示的是上次缓存的节点数据'),
      leading: GlyphIcon(AppGlyphs.warning),
      actions: [SizedBox.shrink()],
    );
  }
}

class AuthPage extends ConsumerStatefulWidget {
  const AuthPage({
    required this.state,
    this.settingsLoader = _loadAuthSettings,
    super.key,
  });

  final AccountState state;
  final AuthSettingsLoader settingsLoader;

  @override
  ConsumerState<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends ConsumerState<AuthPage> {
  _AuthMode _mode = _AuthMode.login;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _inviteCode = TextEditingController();
  String? _error;
  String? _notice;
  bool _busy = false;
  bool _sending = false;
  bool _hidePassword = true;
  bool _settingsFailed = false;
  bool _refreshingRound = false;
  AuthSettings? _settings;
  String? _suffix;
  OssConfig? _settingsRequestConfig;
  Future<void>? _settingsRequest;
  int _settingsGeneration = 0;

  String _t(String zh, String en) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  String get _address {
    final text = _email.text.trim();
    return text.isEmpty || text.contains('@') || _suffix == null
        ? text
        : '$text@$_suffix';
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadSettings());
  }

  @override
  void didUpdateWidget(AuthPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state.oss, widget.state.oss)) {
      unawaited(_loadSettings());
    }
  }

  Future<void> _loadSettings() {
    final config = widget.state.oss;
    if (config == null || config.apis.isEmpty) {
      _settingsRequest = null;
      _settingsRequestConfig = null;
      _settingsGeneration++;
      if (mounted) {
        setState(() {
          _settings = null;
          _settingsFailed = true;
          _suffix = null;
        });
      } else {
        _settings = null;
        _settingsFailed = true;
        _suffix = null;
      }
      return Future.value();
    }
    final inFlight = _settingsRequest;
    if (inFlight != null && identical(_settingsRequestConfig, config)) {
      return inFlight;
    }
    late final Future<void> request;
    request = _fetchSettings(config).whenComplete(() {
      if (identical(_settingsRequest, request)) {
        _settingsRequest = null;
        _settingsRequestConfig = null;
      }
    });
    _settingsRequest = request;
    _settingsRequestConfig = config;
    return request;
  }

  Future<void> _fetchSettings(OssConfig config) async {
    final generation = ++_settingsGeneration;
    if (mounted) {
      setState(() {
        _settings = null;
        _settingsFailed = false;
        _suffix = null;
      });
    }
    try {
      final settings = await widget.settingsLoader(config);
      if (!mounted ||
          generation != _settingsGeneration ||
          !identical(config, widget.state.oss)) {
        return;
      }
      setState(() {
        _settings = settings;
        _suffix = settings.suffixes.firstOrNull;
      });
    } on Exception {
      if (mounted &&
          generation == _settingsGeneration &&
          identical(config, widget.state.oss)) {
        setState(() => _settingsFailed = true);
      }
    }
  }

  bool get _noConfig => widget.state.oss == null;

  bool get _networkError => !_noConfig && _settingsFailed;

  void _handleBoltPressed() {
    if (_refreshingRound) return;
    if (!_noConfig && !_networkError) return;
    unawaited(_refreshRound());
  }

  Future<void> _refreshRound() async {
    if (_refreshingRound) return;
    setState(() => _refreshingRound = true);
    try {
      await ref.read(accountProvider).refreshOss();
      if (!mounted) return;
      await _loadSettings();
    } finally {
      if (mounted) setState(() => _refreshingRound = false);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _inviteCode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final controller = ref.read(accountProvider);
    controller.clearError();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      switch (_mode) {
        case _AuthMode.login:
          await controller.login(_address, _password.text);
        case _AuthMode.register:
          await controller.register(
            _address,
            _password.text,
            inviteCode: _inviteCode.text,
            emailCode: _settings?.emailCode == true ? _code.text.trim() : '',
          );
        case _AuthMode.reset:
          await controller.resetPassword(
            email: _address,
            password: _password.text,
            code: _code.text.trim(),
          );
          if (mounted) {
            _changeMode(
              _AuthMode.login,
              notice: _t('密码已重置，请登录', 'Password reset. Please sign in.'),
            );
          }
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    final controller = ref.read(accountProvider);
    controller.clearError();
    setState(() {
      _sending = true;
      _error = null;
      _notice = null;
    });
    try {
      await controller.sendEmailCode(
        _address,
        _mode == _AuthMode.register ? 'register' : 'reset',
      );
      if (mounted) {
        setState(() => _notice = _t('验证码已发送', 'Verification code sent'));
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String _modeLabel(_AuthMode mode) => switch (mode) {
    _AuthMode.login => _t('登录', 'Sign in'),
    _AuthMode.register => _t('注册', 'Register'),
    _AuthMode.reset => _t('忘记密码', 'Forgot password'),
  };

  Glyph _modeGlyph(_AuthMode mode) => switch (mode) {
    _AuthMode.login => AppGlyphs.lock,
    _AuthMode.register => AppGlyphs.account,
    _AuthMode.reset => AppGlyphs.key,
  };

  ({String title, String subtitle}) get _headerText {
    final noConfig = _t('无配置', 'No configuration');
    if (_refreshingRound) {
      return (
        title: _noConfig ? noConfig : _t('网络异常', 'Network error'),
        subtitle: _t('正在重新连接…', 'Reconnecting…'),
      );
    }
    if (_noConfig) return (title: noConfig, subtitle: noConfig);
    if (_networkError) {
      return (
        title: _t('网络异常', 'Network error'),
        subtitle: _t('点击上方闪电按钮刷新', 'Tap the lightning button above to refresh'),
      );
    }
    final brand = widget.state.oss?.brand.name ?? '';
    return (title: brand, subtitle: _t('欢迎使用 $brand', 'Welcome to $brand'));
  }

  @override
  Widget build(BuildContext context) {
    final restoring =
        widget.state.status == AccountStatus.authenticating &&
        widget.state.remainingSeconds != null;
    final colors = context.colorScheme;
    final login = _mode == _AuthMode.login;
    final register = _mode == _AuthMode.register;
    final title = _modeLabel(_mode);
    final website = widget.state.oss?.officialWebsite ?? '';
    final header = _headerText;
    final attention = _noConfig || _networkError;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.45, -0.55),
            radius: 1.05,
            colors: [
              Color.alphaBlend(
                colors.primary.withValues(alpha: 0.30),
                colors.surface,
              ),
              colors.surfaceContainer,
            ],
          ),
        ),
        child: SafeArea(
          child: CustomScrollView(
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: Column(
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _AuthToolbarButton(
                                width: 128,
                                glyph: AppGlyphs.send,
                                label: _t('联系客服', 'Support'),
                                onPressed: _openCustomerService,
                              ),
                              _AuthToolbarButton(
                                width: 128,
                                glyph: AppGlyphs.language,
                                label: _t('访问官网', 'Website'),
                                onPressed: website.isEmpty
                                    ? null
                                    : () => InternalBrowserPage.open(
                                        context,
                                        website,
                                        title: _t('官网', 'Website'),
                                      ),
                              ),
                              PopupMenuButton<String>(
                                tooltip: _t('选择语言', 'Language'),
                                onSelected: (locale) => ref
                                    .read(appSettingProvider.notifier)
                                    .update(
                                      (state) => state.copyWith(
                                        locale: locale.isEmpty ? null : locale,
                                      ),
                                    ),
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                    value: '',
                                    child: Text(_t('跟随系统', 'System default')),
                                  ),
                                  for (final locale
                                      in AppLocalizations
                                          .delegate
                                          .supportedLocales)
                                    PopupMenuItem(
                                      value: locale.toString(),
                                      child: Text(locale.label),
                                    ),
                                ],
                                child: const _AuthToolbarSurface(
                                  width: 48,
                                  child: GlyphIcon(
                                    AppGlyphs.language,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: _AuthBoltButton(
                                refreshing: _refreshingRound,
                                attention: attention,
                                tooltip: _t('刷新网络连接', 'Refresh connection'),
                                onPressed: _handleBoltPressed,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              header.title,
                              textAlign: TextAlign.center,
                              style: AppTextStyle.title1
                                  .of(context, emphasized: true)
                                  .copyWith(color: colors.primary),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              header.subtitle,
                              textAlign: TextAlign.center,
                              style: context.listSubtitleStyle,
                            ),
                            const SizedBox(height: 22),
                            Material(
                              color: context.raisedSurfaceLevel.colorOf(colors),
                              shape: AppShape.xl,
                              elevation: 3,
                              child: Padding(
                                padding: const EdgeInsets.all(22),
                                child:
                                    restoring ||
                                        widget.state.status ==
                                            AccountStatus.loading
                                    ? Column(
                                        spacing: 12,
                                        children: [
                                          Text(
                                            _t(
                                              '正在恢复登录…',
                                              'Restoring your session…',
                                            ),
                                          ),
                                          const LinearProgressIndicator(),
                                        ],
                                      )
                                    : _form(title, login, register),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: Row(
                            spacing: 8,
                            children: [
                              for (final mode in _AuthMode.values)
                                Expanded(
                                  child: _AuthModeCard(
                                    key: ValueKey('auth-mode-${mode.name}'),
                                    glyph: _modeGlyph(mode),
                                    label: _modeLabel(mode),
                                    selected: mode == _mode,
                                    onTap: _busy
                                        ? null
                                        : () => _changeMode(mode),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _form(String title, bool login, bool register) {
    final error = _error ?? widget.state.error;
    final closed = register && _settings?.closed == true;
    final captchaRequired =
        register && !closed && _settings?.captchaKey.isNotEmpty == true;
    final canSubmit = !_busy && _addressAvailable(register) && !closed;
    return AutofillGroup(
      child: Column(
        spacing: 14,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (closed)
            Text(
              _t('本站已关闭注册', 'Registration is closed'),
              style: context.listCaptionStyle.copyWith(
                color: context.colorScheme.error,
              ),
            ),
          if (captchaRequired)
            Text(
              _t(
                '当前站点需要人机验证，请前往官网完成注册',
                'Human verification is required. Please register on the website.',
              ),
              style: context.listCaptionStyle,
            ),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(
              prefixIcon: const GlyphIcon(AppGlyphs.account),
              labelText: _t('邮箱', 'Email'),
              suffixIcon: _suffix == null
                  ? null
                  : PopupMenuButton<String>(
                      tooltip: _t('选择邮箱后缀', 'Email domain'),
                      onSelected: (value) => setState(() => _suffix = value),
                      itemBuilder: (_) => [
                        for (final suffix in _settings!.suffixes.toSet())
                          PopupMenuItem(value: suffix, child: Text('@$suffix')),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                '@$_suffix',
                                style: context.listCaptionStyle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const GlyphIcon(AppGlyphs.chevronDown, size: 14),
                          ],
                        ),
                      ),
                    ),
              suffixIconConstraints: const BoxConstraints(
                maxWidth: 135,
                minHeight: 44,
              ),
            ),
          ),
          TextField(
            controller: _password,
            obscureText: _hidePassword,
            autocorrect: false,
            autofillHints: login
                ? const [AutofillHints.password]
                : const [AutofillHints.newPassword],
            decoration: InputDecoration(
              prefixIcon: const GlyphIcon(AppGlyphs.lock),
              labelText: login || register
                  ? _t('密码', 'Password')
                  : _t('新密码', 'New password'),
              suffixIcon: IconButton(
                tooltip: _hidePassword
                    ? _t('显示密码', 'Show password')
                    : _t('隐藏密码', 'Hide password'),
                onPressed: () => setState(() => _hidePassword = !_hidePassword),
                icon: GlyphIcon(
                  _hidePassword ? AppGlyphs.eye : AppGlyphs.eyeOff,
                ),
              ),
            ),
          ),
          if (register)
            TextField(
              controller: _inviteCode,
              decoration: InputDecoration(
                prefixIcon: const GlyphIcon(AppGlyphs.key),
                labelText: _settings?.inviteRequired == true
                    ? _t('邀请码', 'Invite code')
                    : _t('邀请码（可选）', 'Invite code (optional)'),
              ),
            ),
          if ((!login && !register) ||
              (register && _settings?.emailCode == true))
            TextField(
              controller: _code,
              decoration: InputDecoration(
                labelText: _t('邮箱验证码', 'Email code'),
                suffixIcon: TextButton(
                  onPressed: _sending || _busy ? null : _sendCode,
                  child: Text(_t('获取验证码', 'Send code')),
                ),
              ),
            ),
          if (register && _settings == null)
            if (_settingsFailed)
              TextButton(
                onPressed: () => unawaited(_loadSettings()),
                child: Text(
                  _t(
                    '注册设置加载失败，点击重试',
                    'Could not load registration settings. Retry',
                  ),
                ),
              )
            else
              const LinearProgressIndicator(),
          if (error != null)
            Text(
              error,
              style: context.listCaptionStyle.copyWith(
                color: context.colorScheme.error,
              ),
            )
          else if (_notice != null)
            Text(
              _notice!,
              style: context.listCaptionStyle.copyWith(
                color: context.colorScheme.primary,
              ),
            ),
          FilledButton(
            onPressed: canSubmit ? _submit : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _busy
                    ? _t('处理中…', 'Working…')
                    : login
                    ? title
                    : register
                    ? _t('注册', 'Register')
                    : _t('重置密码', 'Reset password'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _addressAvailable(bool register) => !register || _settings != null;

  void _changeMode(_AuthMode mode, {String? notice}) {
    ref.read(accountProvider).clearError();
    setState(() {
      _mode = mode;
      _error = null;
      _notice = notice;
      _code.clear();
      _hidePassword = true;
    });
  }

  Future<void> _openCustomerService() async {
    final configuredUrl = widget.state.oss?.customerService.url;
    final url = configuredUrl == null || configuredUrl.isEmpty
        ? defaultCustomerServiceUrl
        : configuredUrl;
    await InternalBrowserPage.open(context, url, title: _t('客服', 'Support'));
  }
}

class _AuthToolbarButton extends StatelessWidget {
  const _AuthToolbarButton({
    required this.width,
    required this.glyph,
    required this.label,
    required this.onPressed,
  });

  final double width;
  final Glyph glyph;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => _AuthToolbarSurface(
    width: width,
    onPressed: onPressed,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 6,
      children: [
        GlyphIcon(glyph, size: 18),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.listSubtitleStyle,
          ),
        ),
      ],
    ),
  );
}

class _AuthToolbarSurface extends StatelessWidget {
  const _AuthToolbarSurface({
    required this.width,
    required this.child,
    this.onPressed,
  });

  final double width;
  final Widget child;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final surface = Material(
      color: colors.secondaryContainer,
      shape: AppShape.md,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: 34,
        child: Center(child: child),
      ),
    );
    if (onPressed == null) return surface;
    return InkWell(customBorder: AppShape.md, onTap: onPressed, child: surface);
  }
}

class _AuthBoltButton extends StatefulWidget {
  const _AuthBoltButton({
    required this.refreshing,
    required this.attention,
    required this.tooltip,
    required this.onPressed,
  });

  final bool refreshing;
  final bool attention;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_AuthBoltButton> createState() => _AuthBoltButtonState();
}

class _AuthBoltButtonState extends State<_AuthBoltButton>
    with TickerProviderStateMixin {
  late final AnimationController _breath;
  late final AnimationController _flash;

  @override
  void initState() {
    super.initState();
    _breath = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    _flash = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.disableAnimations) {
      _breath.stop();
      _breath.value = 0;
      _flash.stop();
      _flash.value = 1;
    } else if (!_breath.isAnimating) {
      _breath.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    _flash.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (!context.disableAnimations) {
      _flash.forward(from: 0);
    }
    HapticFeedback.lightImpact();
    widget.onPressed();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final primary = colors.primary;
    final foreground = colors.onPrimary;
    final button = Material(
      color: primary,
      shape: AppShape.circle,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: AppShape.circle,
        onTap: _handleTap,
        splashColor: foreground.withValues(alpha: 0.28),
        highlightColor: foreground.withValues(alpha: 0.12),
        child: SizedBox.square(
          dimension: 72,
          child: Center(
            child: widget.refreshing
                ? CommonCircleLoading(size: 30, color: foreground)
                : GlyphIcon(
                    AppGlyphs.bolt,
                    size: 36,
                    fill: 1,
                    color: foreground,
                  ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        child: SizedBox.square(
          dimension: 100,
          child: AnimatedBuilder(
            animation: Listenable.merge([_breath, _flash]),
            child: ElasticPress(child: button),
            builder: (context, child) {
              final pulse = Curves.easeInOut.transform(_breath.value);
              final amplitude = widget.attention ? 0.07 : 0.032;
              final scale = 1 + amplitude * pulse;
              final glowAlpha =
                  (widget.attention ? 0.48 : 0.24) * (0.55 + 0.45 * pulse);
              final glowBlur =
                  (widget.attention ? 26.0 : 18.0) +
                  (widget.attention ? 18.0 : 10.0) * pulse;
              final glowSpread =
                  (widget.attention ? 2.0 : 1.0) +
                  (widget.attention ? 5.0 : 3.0) * pulse;
              final flash = Curves.easeOut.transform(_flash.value);
              final showFlash = _flash.value > 0 && _flash.value < 1;
              return Stack(
                alignment: Alignment.center,
                children: [
                  if (showFlash)
                    IgnorePointer(
                      child: Opacity(
                        opacity: (1 - flash).clamp(0.0, 1.0),
                        child: Transform.scale(
                          scale: 1 + 0.55 * flash,
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: primary.withValues(alpha: 0.7),
                                width: 2.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Transform.scale(
                    scale: scale,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: primary.withValues(
                              alpha: glowAlpha.clamp(0.0, 1.0),
                            ),
                            blurRadius: glowBlur,
                            spreadRadius: glowSpread,
                          ),
                        ],
                      ),
                      child: child,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AuthModeCard extends StatelessWidget {
  const _AuthModeCard({
    super.key,
    required this.glyph,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Glyph glyph;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    const shape = AppShape.lg;
    final background = selected
        ? colors.primaryContainer
        : context.raisedSurfaceLevel.colorOf(colors);
    final foreground = selected
        ? colors.onPrimaryContainer
        : colors.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: background,
        shape: shape,
        elevation: selected ? 3 : 0,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: shape,
          onTap: onTap,
          child: SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 3,
                children: [
                  GlyphIcon(
                    glyph,
                    size: 20,
                    color: selected ? colors.primary : foreground,
                  ),
                  SizedBox(
                    height: 20,
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.center,
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: AppTextStyle.subheadline
                            .of(context, emphasized: selected)
                            .copyWith(color: foreground),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
