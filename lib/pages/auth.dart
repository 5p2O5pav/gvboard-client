import 'dart:async';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common/auth_activity.dart';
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

typedef AuthSettingsLoader =
    Future<AuthSettings> Function(
      OssConfig config,
      AuthActivityCallback onActivity,
    );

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

class AuthPage extends ConsumerStatefulWidget {
  const AuthPage({required this.state, this.settingsLoader, super.key});

  final AccountState state;
  final AuthSettingsLoader? settingsLoader;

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
  bool _settingsLoading = false;
  bool _refreshingRound = false;
  bool _showActivityDetails = false;
  bool _roundOssFailed = false;
  bool _roundSiteApiFailed = false;
  bool _roundSiteConfigFailed = false;
  bool _networkUnavailable = false;
  int _lastProcessedActivityId = -1;
  late final AuthActivityLog _log;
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
    _log = ref.read(accountProvider).authLog;
    _log.addListener(_onActivityLogChanged);
    _processActivityEntries();
    unawaited(_loadSettings());
  }

  void _onActivityLogChanged() {
    if (!mounted) return;
    if (_processActivityEntries()) setState(() {});
  }

  bool _processActivityEntries() {
    var changed = false;
    for (final entry in _log.entries) {
      if (entry.id <= _lastProcessedActivityId) continue;
      _lastProcessedActivityId = entry.id;
      if (_applyRoundActivity(entry.activity)) changed = true;
    }
    return changed;
  }

  bool _applyRoundActivity(AuthActivity activity) {
    var changed = false;
    void mark(void Function() update) {
      final before = (
        _roundOssFailed,
        _roundSiteApiFailed,
        _roundSiteConfigFailed,
        _networkUnavailable,
      );
      update();
      final after = (
        _roundOssFailed,
        _roundSiteApiFailed,
        _roundSiteConfigFailed,
        _networkUnavailable,
      );
      if (before != after) changed = true;
    }

    switch (activity.type) {
      case AuthActivityType.ossRemoteFailed ||
          AuthActivityType.ossRefreshFailed:
        mark(() => _roundOssFailed = true);
      case AuthActivityType.siteFailureTerminal:
        mark(() => _roundSiteApiFailed = true);
      case AuthActivityType.siteWebsiteMissing ||
          AuthActivityType.siteWebsiteInvalid ||
          AuthActivityType.siteFailed:
        mark(() => _roundSiteConfigFailed = true);
      case AuthActivityType.ossRemoteSuccess ||
          AuthActivityType.siteSuccess ||
          AuthActivityType.siteSuccessNoSuffix ||
          AuthActivityType.siteWebsiteSuccess:
        mark(() {
          _roundOssFailed = false;
          _roundSiteApiFailed = false;
          _roundSiteConfigFailed = false;
          _networkUnavailable = false;
        });
      default:
        break;
    }
    if (_roundOssFailed &&
        _roundSiteApiFailed &&
        _roundSiteConfigFailed &&
        !_networkUnavailable) {
      mark(() => _networkUnavailable = true);
    }
    return changed;
  }

  void _resetRoundFlags() {
    _roundOssFailed = false;
    _roundSiteApiFailed = false;
    _roundSiteConfigFailed = false;
    _networkUnavailable = false;
  }

  @override
  void didUpdateWidget(AuthPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state.oss, widget.state.oss)) {
      unawaited(_loadSettings());
    }
  }

  Future<void> _loadSettings({OssConfig? config}) {
    final target = config ?? widget.state.oss;
    if (target == null || target.apis.isEmpty) {
      _settingsRequest = null;
      _settingsRequestConfig = null;
      _settingsGeneration++;
      if (mounted) {
        setState(() {
          _settings = null;
          _settingsFailed = true;
          _settingsLoading = false;
          _suffix = null;
        });
      } else {
        _settings = null;
        _settingsFailed = true;
        _settingsLoading = false;
        _suffix = null;
      }
      return Future.value();
    }
    final inFlight = _settingsRequest;
    if (inFlight != null && identical(_settingsRequestConfig, target)) {
      return inFlight;
    }
    late final Future<void> request;
    request = _fetchSettings(target).whenComplete(() {
      if (identical(_settingsRequest, request)) {
        _settingsRequest = null;
        _settingsRequestConfig = null;
      }
    });
    _settingsRequest = request;
    _settingsRequestConfig = target;
    return request;
  }

  Future<void> _fetchSettings(OssConfig config) async {
    final generation = ++_settingsGeneration;
    if (mounted) {
      setState(() {
        _settings = null;
        _settingsFailed = false;
        _settingsLoading = true;
        _suffix = null;
      });
    }
    String? pendingApiId;
    void onActivity(AuthActivity activity) {
      if (!mounted || generation != _settingsGeneration) return;
      switch (activity.type) {
        case AuthActivityType.siteAttempt:
          pendingApiId = activity.apiId;
        case AuthActivityType.siteFailureRetryNext ||
            AuthActivityType.siteFailureRetrySame ||
            AuthActivityType.siteFailureTerminal ||
            AuthActivityType.siteWebsiteAttempt ||
            AuthActivityType.siteWebsiteSuccess ||
            AuthActivityType.siteWebsiteMissing ||
            AuthActivityType.siteWebsiteInvalid:
          pendingApiId = null;
        default:
          break;
      }
      _log.add(activity);
    }

    try {
      final loader = widget.settingsLoader;
      final settings = await (loader != null
          ? loader(config, onActivity)
          : _loadSettingsFromServer(config, onActivity));
      if (!mounted || generation != _settingsGeneration) return;
      final selectedApiId = pendingApiId;
      if (selectedApiId != null) {
        ref
            .read(accountProvider)
            .recordPreferredApi(config.ossId, selectedApiId);
      }
      setState(() {
        _settings = settings;
        _settingsFailed = false;
        _settingsLoading = false;
        _suffix = settings.suffixes.firstOrNull;
      });
      onActivity(
        AuthActivity(
          phase: AuthActivityPhase.site,
          type: settings.suffixes.isEmpty
              ? AuthActivityType.siteSuccessNoSuffix
              : AuthActivityType.siteSuccess,
          count: settings.suffixes.length,
        ),
      );
    } on Object catch (error) {
      if (!mounted || generation != _settingsGeneration) return;
      setState(() {
        _settingsFailed = true;
        _settingsLoading = false;
      });
      onActivity(
        AuthActivity(
          phase: AuthActivityPhase.site,
          type: AuthActivityType.siteFailed,
          failure: _failureFrom(error),
        ),
      );
    }
  }

  Future<AuthSettings> _loadSettingsFromServer(
    OssConfig config,
    AuthActivityCallback onActivity,
  ) {
    final preferred = ref.read(accountProvider).preferredApiIdFor(config.ossId);
    final api = GvboardApi(config)..selectApi(preferred);
    return api.registrationOptions(onActivity: onActivity);
  }

  AuthFailureInfo _failureFrom(Object error) {
    if (error is GvboardApiException) {
      final status = error.statusCode;
      return AuthFailureInfo(
        kind: status == null
            ? AuthFailureKind.server
            : status >= 500
            ? AuthFailureKind.server
            : AuthFailureKind.http,
        statusCode: status,
        detail: error.message,
      );
    }
    if (error is FormatException) {
      return AuthFailureInfo(
        kind: AuthFailureKind.format,
        detail: error.message,
      );
    }
    return AuthFailureInfo(kind: AuthFailureKind.unknown, detail: '$error');
  }

  bool get _noConfig => widget.state.oss == null;

  bool get _networkError => !_noConfig && _settingsFailed;

  void _handleBoltPressed() {
    if (_refreshingRound) return;
    unawaited(_refreshRound());
  }

  Future<void> _refreshRound() async {
    if (_refreshingRound) return;
    _log.clear();
    setState(() {
      _refreshingRound = true;
      _showActivityDetails = false;
      _resetRoundFlags();
    });
    try {
      final controller = ref.read(accountProvider);
      await controller.refreshOss(onActivity: _log.add);
      if (!mounted) return;
      await _loadSettings(config: controller.state.oss ?? widget.state.oss);
    } finally {
      if (mounted) setState(() => _refreshingRound = false);
    }
  }

  @override
  void dispose() {
    _log.removeListener(_onActivityLogChanged);
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _inviteCode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final controller = ref.read(accountProvider);
    controller.clearError();
    controller.authLog.clear();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _showActivityDetails = false;
    });
    try {
      switch (_mode) {
        case _AuthMode.login:
          await controller.login(
            _address,
            _password.text,
            onActivity: controller.authLog.add,
          );
        case _AuthMode.register:
          await controller.register(
            _address,
            _password.text,
            inviteCode: _inviteCode.text,
            emailCode: _settings?.emailCode == true ? _code.text.trim() : '',
            onActivity: controller.authLog.add,
          );
        case _AuthMode.reset:
          await controller.resetPassword(
            email: _address,
            password: _password.text,
            code: _code.text.trim(),
            onActivity: controller.authLog.add,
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
    controller.authLog.clear();
    setState(() {
      _sending = true;
      _error = null;
      _notice = null;
      _showActivityDetails = false;
    });
    try {
      await controller.sendEmailCode(
        _address,
        _mode == _AuthMode.register ? 'register' : 'reset',
        onActivity: controller.authLog.add,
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
    final brand = widget.state.oss?.brand.name ?? '';
    if (_refreshingRound) {
      return (
        title: _noConfig ? noConfig : brand,
        subtitle: _t('正在重连…', 'Reconnecting…'),
      );
    }
    if (_noConfig) {
      return (
        title: noConfig,
        subtitle: _t(
          '请点击上方闪电按钮刷新',
          'Tap the lightning button above to refresh',
        ),
      );
    }
    if (_networkUnavailable) {
      return (
        title: brand,
        subtitle: _t(
          '请点击上方闪电按钮刷新',
          'Tap the lightning button above to refresh',
        ),
      );
    }
    if (_networkError) {
      return (
        title: brand,
        subtitle: _t(
          '请手动填写完整账号尝试登录',
          'Please enter your full account to sign in',
        ),
      );
    }
    return (title: brand, subtitle: _t('欢迎使用 $brand', 'Welcome to $brand'));
  }

  Widget _buildActivityPanel(BuildContext context) {
    final log = _log;
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final entries = log.entries;
        if (entries.isEmpty) return const SizedBox.shrink();
        final latest = entries.last.activity;
        final busy = _refreshingRound || _busy || _sending || _settingsLoading;
        final colors = context.colorScheme;
        void toggle() =>
            setState(() => _showActivityDetails = !_showActivityDetails);

        final summary = _activitySummaryRow(
          context,
          latest,
          busy: busy,
          showChevron: !_showActivityDetails,
        );
        final Widget content;
        if (!_showActivityDetails) {
          content = Tooltip(
            message: _t('查看实时状态', 'View live status'),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('auth-activity-toggle'),
                borderRadius: BorderRadius.circular(18),
                onTap: toggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: summary,
                ),
              ),
            ),
          );
        } else {
          final previous = entries.sublist(0, entries.length - 1);
          content = Container(
            key: const ValueKey('auth-activity-details'),
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 4),
            decoration: BoxDecoration(
              color: context.raisedSurfaceLevel.colorOf(colors),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: summary,
                ),
                if (previous.isNotEmpty) ...[
                  Divider(
                    height: 16,
                    color: colors.outlineVariant.withValues(alpha: 0.45),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 150),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var index = 0; index < previous.length; index++)
                            _activityTimelineRow(
                              context,
                              previous[index].activity,
                              last: index == previous.length - 1,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    _activityAction(
                      context,
                      _t('复制诊断信息', 'Copy diagnostics'),
                      () => _copyDiagnostics(log),
                    ),
                    _activityAction(
                      context,
                      _t('收起', 'Collapse'),
                      toggle,
                      key: const ValueKey('auth-activity-collapse'),
                    ),
                  ],
                ),
              ],
            ),
          );
        }
        return AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: content,
        );
      },
    );
  }

  Widget _activitySummaryRow(
    BuildContext context,
    AuthActivity activity, {
    required bool busy,
    required bool showChevron,
  }) {
    final colors = context.colorScheme;
    final text = _networkUnavailable
        ? _t('当前网络不可用', 'Network unavailable')
        : _formatActivity(activity);
    final Widget indicator;
    if (busy) {
      indicator = SizedBox.square(
        dimension: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: colors.primary),
      );
    } else if (activity.isFailure) {
      indicator = GlyphIcon(AppGlyphs.error, size: 16, color: colors.error);
    } else {
      indicator = GlyphIcon(
        AppGlyphs.info,
        size: 16,
        color: colors.onSurfaceVariant,
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      spacing: 6,
      children: [
        SizedBox(width: 16, height: 18, child: Center(child: indicator)),
        Expanded(
          child: Text(
            text,
            style: context.listCaptionStyle.copyWith(
              color: activity.isFailure
                  ? colors.error
                  : colors.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (showChevron)
          GlyphIcon(
            AppGlyphs.chevronDown,
            size: 16,
            color: colors.onSurfaceVariant,
          ),
      ],
    );
  }

  Widget _activityTimelineRow(
    BuildContext context,
    AuthActivity activity, {
    required bool last,
  }) {
    final colors = context.colorScheme;
    final failed = activity.isFailure;
    final dotColor = failed ? colors.error : colors.outline;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 14,
            child: Column(
              children: [
                const SizedBox(height: 5),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor,
                  ),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      color: colors.outlineVariant.withValues(alpha: 0.65),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 8),
              child: Text(
                _formatActivity(activity),
                style: context.listCaptionStyle.copyWith(
                  color: failed ? colors.error : colors.onSurfaceVariant,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _activityAction(
    BuildContext context,
    String label,
    VoidCallback onPressed, {
    Key? key,
  }) {
    return TextButton(
      key: key,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 30),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        textStyle: context.listCaptionStyle,
      ),
      child: Text(label),
    );
  }

  Future<void> _copyDiagnostics(AuthActivityLog log) async {
    final lines = [
      for (final entry in log.entries)
        '${_formatTime(entry.timestamp)} ${_formatActivity(entry.activity)}',
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(_t('诊断信息已复制', 'Diagnostics copied')),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  String _phaseInterfaceLabel(AuthActivityPhase phase) => switch (phase) {
    AuthActivityPhase.login => _t('登录接口', 'sign-in endpoint'),
    AuthActivityPhase.register => _t('注册接口', 'registration endpoint'),
    AuthActivityPhase.reset => _t('重置密码接口', 'password reset endpoint'),
    AuthActivityPhase.emailCode => _t('验证码接口', 'verification code endpoint'),
    AuthActivityPhase.site => _t('站点设置接口', 'site settings endpoint'),
    AuthActivityPhase.oss => _t('OSS 接口', 'OSS endpoint'),
  };

  String _failureReason(AuthFailureInfo? failure) {
    if (failure == null) return _t('请求失败', 'request failed');
    return switch (failure.kind) {
      AuthFailureKind.timeout => _t('连接超时', 'timed out'),
      AuthFailureKind.connection => _t('网络连接失败', 'network connection failed'),
      AuthFailureKind.tls => _t('TLS 证书错误', 'TLS certificate error'),
      AuthFailureKind.http =>
        failure.statusCode == null
            ? _t('服务器异常', 'server exception')
            : _t(
                '返回 HTTP ${failure.statusCode}',
                'returned HTTP ${failure.statusCode}',
              ),
      AuthFailureKind.server =>
        failure.statusCode == null
            ? (failure.detail.isEmpty
                  ? _t('服务器异常', 'server error')
                  : failure.detail)
            : _t(
                '服务器异常（HTTP ${failure.statusCode}）',
                'server error (HTTP ${failure.statusCode})',
              ),
      AuthFailureKind.decrypt => _t('OSS 解密失败', 'OSS decryption failed'),
      AuthFailureKind.format => _t('配置格式无效', 'invalid configuration format'),
      AuthFailureKind.unknown =>
        failure.detail.isEmpty ? _t('网络异常', 'network error') : failure.detail,
    };
  }

  String _formatActivity(AuthActivity activity) {
    switch (activity.type) {
      case AuthActivityType.ossLocalReading:
        return _t('读取本地 OSS 配置', 'Reading local OSS configuration');
      case AuthActivityType.ossLocalFound:
        return _t('发现本地 OSS 配置', 'Found local OSS configuration');
      case AuthActivityType.ossLocalMissing:
        return _t('未找到本地 OSS 配置', 'No local OSS configuration found');
      case AuthActivityType.ossRemoteAttempt:
        return _t(
          '获取远程 OSS 配置（线路 ${activity.attempt}/${activity.total}）',
          'Fetching remote OSS configuration (line ${activity.attempt}/${activity.total})',
        );
      case AuthActivityType.ossRemoteFailureRetryNext:
        final reason = _failureReason(activity.failure);
        return _t('$reason，尝试下一条线路', 'Trying next line ($reason)');
      case AuthActivityType.ossRemoteSuccess:
        return _t(
          '已获取远程 OSS 配置（线路 ${activity.attempt}/${activity.total}）',
          'Remote OSS loaded (line ${activity.attempt}/${activity.total})',
        );
      case AuthActivityType.ossRemoteFailed:
        return _t('远程 OSS 配置加载失败', 'Remote OSS load failed');
      case AuthActivityType.ossSearchingLocal:
        return _t('查找本地 OSS 配置', 'Searching local OSS configuration');
      case AuthActivityType.ossCheckingBundled:
        return _t('检查打包 OSS 配置', 'Checking bundled OSS configuration');
      case AuthActivityType.ossBundledFound:
        return _t('发现打包 OSS 配置', 'Found bundled OSS configuration');
      case AuthActivityType.ossBundledMissing:
        return _t('未找到打包 OSS 配置', 'No bundled OSS configuration');
      case AuthActivityType.ossCheckingCache:
        return _t('检查缓存 OSS 配置', 'Checking cached OSS configuration');
      case AuthActivityType.ossCacheFound:
        return _t('发现缓存 OSS 配置', 'Found cached OSS configuration');
      case AuthActivityType.ossCacheMissing:
        return _t('未找到缓存 OSS 配置', 'No cached OSS configuration');
      case AuthActivityType.ossRefreshFailed:
        final reason = _failureReason(activity.failure);
        return _t(
          'OSS 刷新失败：$reason，使用当前配置',
          'OSS refresh failed: $reason; using current configuration',
        );
      case AuthActivityType.siteAttempt:
        return _t(
          '获取站点设置（线路 ${activity.attempt}/${activity.total}）',
          'Loading site settings (line ${activity.attempt}/${activity.total})',
        );
      case AuthActivityType.siteFailureRetryNext:
        final reason = _failureReason(activity.failure);
        return _t('$reason，尝试下一条线路', 'Trying next line ($reason)');
      case AuthActivityType.siteFailureRetrySame:
      case AuthActivityType.authFailureRetrySame:
        final reason = _failureReason(activity.failure);
        return _t(
          '$reason，重试（${activity.retry}/${activity.retryTotal}）',
          'Retrying (${activity.retry}/${activity.retryTotal}): $reason',
        );
      case AuthActivityType.siteFailureTerminal:
        return _t(
          '站点设置接口不可用：${_failureReason(activity.failure)}',
          'Site settings endpoint unavailable: ${_failureReason(activity.failure)}',
        );
      case AuthActivityType.siteWebsiteAttempt:
        return _t('正在读取站点配置', 'Reading site configuration');
      case AuthActivityType.siteWebsiteSuccess:
        return _t('已读取站点配置', 'Site configuration loaded');
      case AuthActivityType.siteWebsiteMissing:
        return _t('未找到站点配置', 'Site configuration not found');
      case AuthActivityType.siteWebsiteInvalid:
        return _t('站点配置格式无效', 'Invalid site configuration');
      case AuthActivityType.siteSuccess:
        return _t('站点设置加载成功', 'Site settings loaded');
      case AuthActivityType.siteSuccessNoSuffix:
        return _t('请手动填写完整账号尝试登录', 'Please enter your full account to sign in');
      case AuthActivityType.siteFailed:
        return _t('请手动填写完整账号尝试登录', 'Please enter your full account to sign in');
      case AuthActivityType.authAttempt:
        final target = _phaseInterfaceLabel(activity.phase);
        return _t(
          '连接$target（线路 ${activity.attempt}/${activity.total}）',
          'Connecting to $target (line ${activity.attempt}/${activity.total})',
        );
      case AuthActivityType.authFailureRetryNext:
        final reason = _failureReason(activity.failure);
        return _t('$reason，尝试下一条线路', 'Trying next line ($reason)');
      case AuthActivityType.authFailureTerminal:
        final target = _phaseInterfaceLabel(activity.phase);
        return _t(
          '$target不可用：${_failureReason(activity.failure)}',
          '$target unavailable: ${_failureReason(activity.failure)}',
        );
      case AuthActivityType.authVerifying:
        final action = switch (activity.phase) {
          AuthActivityPhase.register => _t('提交注册信息', 'Submitting registration'),
          AuthActivityPhase.reset => _t(
            '提交密码重置请求',
            'Submitting password reset',
          ),
          AuthActivityPhase.emailCode => _t('发送邮箱验证码', 'Sending email code'),
          _ => _t('验证账号密码', 'Verifying email and password'),
        };
        return '$action${activity.attempt == null ? '' : _t('（线路 ${activity.attempt}/${activity.total}）', ' (line ${activity.attempt}/${activity.total})')}';
      case AuthActivityType.authLoadingUser:
        return _t('加载账号信息', 'Loading account information');
      case AuthActivityType.authSaving:
        return _t('保存登录状态', 'Saving session');
      case AuthActivityType.authSuccess:
        return switch (activity.phase) {
          AuthActivityPhase.register => _t('注册成功', 'Registration successful'),
          AuthActivityPhase.reset => _t('密码重置成功', 'Password reset successful'),
          AuthActivityPhase.emailCode => _t('验证码已发送', 'Verification code sent'),
          _ => _t('登录成功', 'Sign in successful'),
        };
      case AuthActivityType.authFailed:
        final detail = activity.failure?.detail.trim();
        final reason = detail != null && detail.isNotEmpty
            ? detail
            : _failureReason(activity.failure);
        return switch (activity.phase) {
          AuthActivityPhase.register => _t(
            '注册失败：$reason',
            'Registration failed: $reason',
          ),
          AuthActivityPhase.reset => _t(
            '重置密码失败：$reason',
            'Password reset failed: $reason',
          ),
          AuthActivityPhase.emailCode => _t(
            '验证码发送失败：$reason',
            'Failed to send code: $reason',
          ),
          _ => _t('登录失败：$reason', 'Sign in failed: $reason'),
        };
    }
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
    final website = widget.state.oss?.siteUrl ?? defaultWebsiteUrl;
    final header = _headerText;
    final attention = _noConfig || _networkError || _networkUnavailable;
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
                                onPressed: _refreshingRound
                                    ? null
                                    : _handleBoltPressed,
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
                            const SizedBox(height: 8),
                            _buildActivityPanel(context),
                            const SizedBox(height: 6),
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
          if (register && _settings == null && !_settingsFailed)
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
          ElasticButton(
            child: FilledButton(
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
  final VoidCallback? onPressed;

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
    final onPressed = widget.onPressed;
    if (onPressed == null) return;
    if (!context.disableAnimations) {
      _flash.forward(from: 0);
    }
    HapticFeedback.lightImpact();
    onPressed();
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
        onTap: widget.onPressed == null ? null : _handleTap,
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
