import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/common/common.dart';
import 'package:gvboard/bootstrap.dart';
import 'package:gvboard/common/system_dns.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:gvboard/l10n/l10n.dart';
import 'package:gvboard/manager/hotkey_manager.dart';
import 'package:gvboard/manager/manager.dart';
import 'package:gvboard/plugins/app.dart';
import 'package:gvboard/providers/providers.dart';
import 'package:gvboard/models/profile.dart';
import 'package:gvboard/state.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'pages/pages.dart';

Widget buildManagerStack({
  required bool isDesktop,
  required Future<void> Function(List<ConnectivityResult> results)
  onConnectivityChanged,
  Stream<ProcessSignal>? terminateSignals,
  required Widget child,
}) {
  final platformApp = isDesktop
      ? WindowHeaderContainer(child: child)
      : VpnManager(child: child);
  final state = AppStateManager(
    child: CoreManager(
      child: ConnectivityManager(
        onConnectivityChanged: onConnectivityChanged,
        child: platformApp,
      ),
    ),
  );
  final platformState = isDesktop
      ? WindowManager(
          terminateSignals: terminateSignals,
          child: TrayManager(
            child: HotKeyManager(child: ProxyManager(child: state)),
          ),
        )
      : AndroidManager(child: TileManager(child: state));
  return LocaleManager(
    child: StatusManager(child: ThemeManager(child: platformState)),
  );
}

class Application extends ConsumerStatefulWidget {
  const Application({super.key});

  @override
  ConsumerState<Application> createState() => ApplicationState();
}

class ApplicationState extends ConsumerState<Application>
    with WidgetsBindingObserver {
  Timer? _autoUpdateProfilesTaskTimer;
  AccountController? _accountController;
  ReconnectScheduler? _reconnectScheduler;
  AccountState? _lastAccountState;
  GvboardApi? _syncedGvboardApi;
  int? _lastSelectedSubscriptionId;
  String _lastSubscriptionSignature = '';
  bool _syncingGvboardSubscriptions = false;
  bool _syncGvboardSubscriptionsAgain = false;
  bool _startupPhase = true;
  bool _startupAccountDirty = false;
  bool _preHasVpn = false;
  List<ConnectivityResult>? _lastConnectivity;
  // Windows can only watch SIGINT and SIGHUP.
  final _terminateSignals = system.isDesktop && !system.isWindows
      ? ProcessSignal.sigterm.watch()
      : null;

  static bool _isForeground(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemNavigator.setFrameworkHandlesBack(true);
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) async {
      if (globalState.navigatorKey.currentContext != null) {
        await bootstrap.attach();
        _watchGvboardAccount();
      } else {
        // 首帧没有 navigator 上下文说明 MaterialApp 未成功挂载，保留退出
        // 行为，但记录原因，避免现场表现为无诊断闪退。
        commonPrint.log('navigatorKey.currentContext is null on first frame');
        exit(0);
      }
      _autoUpdateProfilesTask();
      if (!safeModeBuild) {
        unawaited(app?.initShortcuts());
      }
    });
  }

  void _watchGvboardAccount() {
    final account = ref.read(accountProvider);
    _accountController = account;
    _lastAccountState = account.state;
    _lastSelectedSubscriptionId = account.selectedSubscriptionId;
    _lastSubscriptionSignature = _subscriptionSignature(account);
    account.addListener(_onGvboardAccountChanged);
    _reconnectScheduler = ReconnectScheduler(
      account: account,
      foreground: _isForeground(WidgetsBinding.instance.lifecycleState),
    )..start();
    unawaited(_runStartupAutoUpdateAndTest());
  }

  void _onGvboardAccountChanged() {
    final account = _accountController;
    if (account == null) return;
    final selectionChanged =
        _lastSelectedSubscriptionId != account.selectedSubscriptionId;
    _lastSelectedSubscriptionId = account.selectedSubscriptionId;
    final subscriptionChanged =
        _lastSubscriptionSignature != _subscriptionSignature(account);
    _lastSubscriptionSignature = _subscriptionSignature(account);
    if (identical(_lastAccountState, account.state)) {
      if (selectionChanged || subscriptionChanged) {
        _triggerGvboardAccountSync();
      }
      return;
    }
    _lastAccountState = account.state;
    if (account.state.status == AccountStatus.online &&
        !identical(_syncedGvboardApi, account.api)) {
      _triggerGvboardAccountSync();
    }
  }

  void _triggerGvboardAccountSync() {
    if (_startupPhase) {
      _startupAccountDirty = true;
      return;
    }
    unawaited(_syncGvboardSubscriptions());
  }

  Future<AccountState> _waitForAccountSettled(AccountController account) async {
    await account.initialOnlineAttempt.timeout(
      const Duration(seconds: 60),
      onTimeout: () {},
    );
    return account.state;
  }

  Future<void> _runStartupAutoUpdateAndTest() async {
    try {
      final account = ref.read(accountProvider);
      final state = await _waitForAccountSettled(account);
      if (!mounted) return;
      if (state.status == AccountStatus.online) {
        _startupAccountDirty = false;
        await _syncGvboardSubscriptions();
        _startupAccountDirty = false;
        if (!dedicatedClientBuild) {
          await ref.read(profilesActionProvider.notifier).autoUpdateProfiles();
        }
      } else if (state.status == AccountStatus.offline) {
        // Offline startup keeps the cached profile and skips auto updating.
      } else {
        return;
      }
      if (!mounted || !dedicatedClientBuild) return;
      if (!await _waitForCoreAndGroups()) return;
      if (!mounted) return;
      await ref.read(proxiesActionProvider.notifier).delayTestStartupGroup();
    } on Object catch (error) {
      commonPrint.log(
        'startup auto update/test failed: $error',
        logLevel: LogLevel.warning,
      );
    } finally {
      _startupPhase = false;
      final dirty = _startupAccountDirty;
      _startupAccountDirty = false;
      if (dirty && mounted) {
        unawaited(_syncGvboardSubscriptions());
      }
    }
  }

  Future<bool> _waitForCoreAndGroups() async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (mounted && DateTime.now().isBefore(deadline)) {
      final connected = ref.read(coreStatusProvider) == CoreStatus.connected;
      final groups = ref.read(groupsProvider);
      if (connected && groups.isNotEmpty) return true;
      if (connected &&
          ref.read(currentProfileProvider) == null &&
          groups.isEmpty) {
        return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return false;
  }

  Future<void> _applyProfileForSync() async {
    debouncer.cancel(FunctionTag.applyProfile);
    try {
      final applied = await ref
          .read(setupActionProvider.notifier)
          .applyProfile(force: true, silence: true);
      if (!applied) {
        commonPrint.log(
          'GVBoard subscription apply failed',
          logLevel: LogLevel.warning,
        );
      }
    } on Object catch (error) {
      commonPrint.log(
        'GVBoard subscription apply failed: $error',
        logLevel: LogLevel.warning,
      );
    }
  }

  String _subscriptionSignature(AccountController account) => account
      .subscriptions
      .map((item) => '${item.id}:${item.subscribeUrl}')
      .join('|');

  Future<void> _syncGvboardSubscriptions() async {
    if (_syncingGvboardSubscriptions) {
      _syncGvboardSubscriptionsAgain = true;
      return;
    }
    final account = ref.read(accountProvider);
    if (account.state.status != AccountStatus.online) return;
    final api = account.api;
    if (api == null) return;
    _syncingGvboardSubscriptions = true;
    _syncedGvboardApi = api;
    try {
      final subscriptions = await account.fetchSubscriptions();
      final selected = account.selectedSubscription;
      final ordered = [
        ...?(selected == null ? null : <GvboardSubscription>[selected]),
        ...subscriptions.where((item) => item.id != selected?.id),
      ];
      for (final item in ordered) {
        final url = item.subscribeUrl;
        if (url.isEmpty || item.banned || item.isExpired) continue;
        final label = '$appName ${item.id}';
        Profile? existing;
        for (final candidate in ref.read(profilesProvider)) {
          if (candidate.label == label) {
            existing = candidate;
            break;
          }
        }
        final profile =
            existing?.copyWith(url: url, autoUpdate: true) ??
            Profile.normal(label: label, url: url);
        final needsDownload = needsSubscriptionProfileDownload(
          existing,
          url: url,
        );
        if (!needsDownload) {
          ref.read(profilesProvider.notifier).put(profile);
          if (ref.read(currentProfileIdProvider) != profile.id) {
            ref.read(currentProfileIdProvider.notifier).value = profile.id;
            await _applyProfileForSync();
          }
          return;
        }
        try {
          await ref
              .read(profilesActionProvider.notifier)
              .updateProfile(profile);
        } on Object catch (error) {
          commonPrint.log(
            'GVBoard subscription update failed: $error',
            logLevel: LogLevel.warning,
          );
          if (existing != null) {
            ref.read(profilesProvider.notifier).put(existing);
            return;
          }
          continue;
        }
        ref.read(currentProfileIdProvider.notifier).value = profile.id;
        await _applyProfileForSync();
        try {
          await account.fetchSubscription(item.id);
        } on Object catch (error) {
          commonPrint.log(
            'GVBoard subscription metadata refresh failed: $error',
            logLevel: LogLevel.warning,
          );
        }
        return;
      }
    } on Object catch (error) {
      commonPrint.log(
        'GVBoard subscription sync failed: $error',
        logLevel: LogLevel.warning,
      );
    } finally {
      _syncingGvboardSubscriptions = false;
      if (_syncGvboardSubscriptionsAgain) {
        _syncGvboardSubscriptionsAgain = false;
        unawaited(_syncGvboardSubscriptions());
      }
    }
  }

  void _autoUpdateProfilesTask() {
    _autoUpdateProfilesTaskTimer = Timer(const Duration(minutes: 20), () async {
      await ref.read(profilesActionProvider.notifier).autoUpdateProfiles();
      await ref.read(resourcesActionProvider.notifier).autoUpdate();
      if (!mounted) {
        return;
      }
      _autoUpdateProfilesTask();
    });
  }

  static bool _sameConnectivity(
    List<ConnectivityResult>? a,
    List<ConnectivityResult> b,
  ) {
    if (a == null || a.length != b.length) return false;
    for (final item in b) {
      if (!a.contains(item)) return false;
    }
    return true;
  }

  Future<void> _handleConnectivityChanged(
    List<ConnectivityResult> results,
  ) async {
    commonPrint.log('connectivityChanged ${results.toString()}');
    unawaited(systemDnsCoordinator?.resync() ?? Future.value());
    unawaited(ref.read(systemActionProvider.notifier).updateLocalIp());
    final hasVpn = results.contains(ConnectivityResult.vpn);
    if (_preHasVpn == hasVpn) {
      ref.read(routeTrackerProvider.notifier).bumpHostEpoch();
      // Android's NetworkObserver tells the Core about a new network itself.
      if (system.isDesktop) {
        debouncer.call(
          FunctionTag.clearDnsCache,
          ref.read(coreActionProvider.notifier).clearDnsCacheOnNetworkChange,
          duration: const Duration(milliseconds: 200),
        );
      }
    }
    _preHasVpn = hasVpn;
    final changed = !_sameConnectivity(_lastConnectivity, results);
    _lastConnectivity = List.of(results);
    if (results.isNotEmpty && changed) {
      _reconnectScheduler?.notifyNetworkAvailable();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _reconnectScheduler?.setForeground(_isForeground(state));
  }

  @override
  Widget build(context) {
    return Consumer(
      builder: (_, ref, child) {
        final locale = ref.watch(
          appSettingProvider.select((state) => state.locale),
        );
        final themeProps = ref.watch(themeSettingProvider);
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorKey: globalState.navigatorKey,
          onNavigationNotification: (_) => true,
          localizationsDelegates: const [
            ZhAppLocalizationDelegate(),
            AppUiLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          builder: (context, child) {
            return ThemeCrossFade(
              child: buildManagerStack(
                isDesktop: system.isDesktop,
                onConnectivityChanged: _handleConnectivityChanged,
                terminateSignals: _terminateSignals,
                child: RemoteFocusAdapter(
                  enabled: system.isTV,
                  floatingKeyboard: app?.floatingKeyboard,
                  child: child!,
                ),
              ),
            );
          },
          scrollBehavior: const BaseScrollBehavior(),
          title: appName,
          locale: getLocaleForString(locale),
          supportedLocales: AppLocalizations.delegate.supportedLocales,
          themeMode: themeProps.themeMode,
          theme: watchAppTheme(ref, Brightness.light),
          darkTheme: watchAppTheme(ref, Brightness.dark),
          themeAnimationStyle: AnimationStyle.noAnimation,
          home: KeyboardInsetHold(child: child!),
        );
      },
      child: const AuthGate(child: HomePage()),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reconnectScheduler?.dispose();
    _reconnectScheduler = null;
    _accountController?.removeListener(_onGvboardAccountChanged);
    _autoUpdateProfilesTaskTimer?.cancel();
    super.dispose();
  }
}
