import 'dart:async';

import 'package:gvboard/account/account.dart';
import 'package:gvboard/common/auth_activity.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:gvboard/pages/auth.dart';
import 'package:gvboard/providers/account.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

class _AuthAccountController extends AccountController {
  _AuthAccountController({
    this.loginError,
    this.sendCodeError,
    this.resetError,
  }) {
    value = const AccountState(status: AccountStatus.unauthenticated);
  }

  GvboardApiException? loginError;
  GvboardApiException? sendCodeError;
  GvboardApiException? resetError;
  final calls = <String>[];
  int refreshCalls = 0;
  Completer<void>? refreshGate;
  OssConfig? refreshedConfig;
  List<AuthActivity> refreshActivities = const [];

  @override
  Future<void> refreshOss({AuthActivityCallback? onActivity}) async {
    refreshCalls++;
    final gate = refreshGate;
    if (gate != null) await gate.future;
    for (final activity in refreshActivities) {
      onActivity?.call(activity);
    }
    final refreshed = refreshedConfig;
    if (refreshed != null) {
      value = AccountState(
        status: AccountStatus.unauthenticated,
        oss: refreshed,
      );
    }
  }

  @override
  Future<void> login(
    String email,
    String password, {
    AuthActivityCallback? onActivity,
  }) async {
    calls.add('login:$email:$password');
    onActivity?.call(
      const AuthActivity(
        phase: AuthActivityPhase.login,
        type: AuthActivityType.authAttempt,
        attempt: 1,
        total: 1,
      ),
    );
    onActivity?.call(
      const AuthActivity(
        phase: AuthActivityPhase.login,
        type: AuthActivityType.authVerifying,
        attempt: 1,
        total: 1,
      ),
    );
    final error = loginError;
    if (error != null) {
      onActivity?.call(
        AuthActivity(
          phase: AuthActivityPhase.login,
          type: AuthActivityType.authFailed,
          failure: AuthFailureInfo(
            kind: AuthFailureKind.http,
            statusCode: error.statusCode,
            detail: error.message,
          ),
        ),
      );
      value = AccountState(
        status: AccountStatus.unauthenticated,
        error: '$error',
      );
      throw error;
    }
    onActivity?.call(
      const AuthActivity(
        phase: AuthActivityPhase.login,
        type: AuthActivityType.authSuccess,
      ),
    );
  }

  @override
  Future<void> register(
    String email,
    String password, {
    String inviteCode = '',
    String emailCode = '',
    AuthActivityCallback? onActivity,
  }) async {
    calls.add('register:$email:$password');
  }

  @override
  Future<void> sendEmailCode(
    String email,
    String scene, {
    AuthActivityCallback? onActivity,
  }) async {
    calls.add('send:$scene:$email');
    final error = sendCodeError;
    if (error != null) throw error;
  }

  @override
  Future<void> resetPassword({
    required String email,
    required String password,
    required String code,
    AuthActivityCallback? onActivity,
  }) async {
    calls.add('reset:$email:$password:$code');
    final error = resetError;
    if (error != null) throw error;
  }
}

class _FakeOssRepository extends OssRepository {
  int calls = 0;
  Completer<List<OssConfig>>? gate;

  @override
  Future<List<OssConfig>> refreshBundled({
    AuthActivityCallback? onActivity,
  }) async {
    calls++;
    final current = gate;
    if (current != null) return current.future;
    return [_testConfig()];
  }
}

OssConfig _testConfig() => OssConfig.fromJson({
  'schema_version': 1,
  'oss_id': 'test',
  'brand': {'name': 'GVBoard'},
  'apis': [
    {'id': 'main', 'base_url': 'https://api.example.com'},
  ],
});

Future<void> _pumpAuth(
  WidgetTester tester,
  _AuthAccountController account, {
  AccountState state = const AccountState(
    status: AccountStatus.unauthenticated,
  ),
  AuthSettingsLoader settingsLoader = _okAuthSettings,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(415, 680);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  addTearDown(account.dispose);
  await tester.pumpWidget(
    TestApp(
      locale: const Locale('en'),
      overrides: [accountProvider.overrideWithValue(account)],
      child: AuthPage(state: state, settingsLoader: settingsLoader),
    ),
  );
  await tester.pumpAndSettle();
}

Future<AuthSettings> _okAuthSettings(
  OssConfig config,
  AuthActivityCallback onActivity,
) async => (
  suffixes: const ['example.com'],
  emailCode: false,
  inviteRequired: false,
  closed: false,
  captchaKey: '',
);

void main() {
  testWidgets('shows backend login errors and clears stale errors', (
    tester,
  ) async {
    final account = _AuthAccountController(
      loginError: const GvboardApiException('邮箱或密码错误', statusCode: 400),
    );
    await _pumpAuth(tester, account);

    await tester.enterText(find.byType(TextField).at(0), 'bad');
    await tester.enterText(find.byType(TextField).at(1), '1');
    final signInButton = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(signInButton);
    await tester.tap(signInButton);
    await tester.pumpAndSettle();

    expect(account.calls, ['login:bad:1']);
    expect(find.text('邮箱或密码错误'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('auth-mode-register')),
    );
    await tester.tap(find.byKey(const ValueKey('auth-mode-register')));
    await tester.pump();
    expect(find.text('邮箱或密码错误'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Register'), findsOneWidget);
  });

  testWidgets('resets a password with a trimmed code and returns to sign in', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(tester, account);

    await tester.ensureVisible(find.byKey(const ValueKey('auth-mode-reset')));
    await tester.tap(find.byKey(const ValueKey('auth-mode-reset')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    await tester.enterText(find.byType(TextField).at(2), ' 123456 ');
    await tester.ensureVisible(find.text('Reset password'));
    await tester.tap(find.text('Reset password'));
    await tester.pumpAndSettle();

    expect(account.calls, ['reset:user@example.com:password123:123456']);
    expect(find.text('Password reset. Please sign in.'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('shows reset password and email code failures from backend', (
    tester,
  ) async {
    final account = _AuthAccountController(
      resetError: const GvboardApiException('邮箱验证码有误', statusCode: 400),
      sendCodeError: const GvboardApiException('邮箱格式不正确', statusCode: 422),
    );
    await _pumpAuth(tester, account);

    await tester.ensureVisible(find.byKey(const ValueKey('auth-mode-reset')));
    await tester.tap(find.byKey(const ValueKey('auth-mode-reset')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'bad');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    await tester.enterText(find.byType(TextField).at(2), '123456');
    await tester.ensureVisible(find.text('Send code'));
    await tester.tap(find.text('Send code'));
    await tester.pumpAndSettle();
    expect(find.text('邮箱格式不正确'), findsOneWidget);

    account.sendCodeError = null;
    await tester.tap(find.text('Send code'));
    await tester.pumpAndSettle();
    expect(find.text('Verification code sent'), findsOneWidget);

    await tester.ensureVisible(find.text('Reset password'));
    await tester.tap(find.text('Reset password'));
    await tester.pumpAndSettle();
    expect(find.text('邮箱验证码有误'), findsOneWidget);
    expect(find.text('Reset password'), findsOneWidget);
  });

  testWidgets('no configuration shows it twice and refreshes once per round', (
    tester,
  ) async {
    final account = _AuthAccountController();
    final gate = Completer<void>();
    account.refreshGate = gate;
    await _pumpAuth(tester, account);

    expect(find.text('No configuration'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );
    expect(find.text('Refresh connection'), findsNothing);

    final bolt = find.byTooltip('Refresh connection');
    await tester.tap(bolt);
    await tester.pump();
    expect(account.refreshCalls, 1);
    expect(find.text('Reconnecting…'), findsOneWidget);
    expect(find.text('No configuration'), findsOneWidget);

    await tester.tap(bolt);
    await tester.pump();
    expect(account.refreshCalls, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting…'), findsNothing);
    expect(find.text('No configuration'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );

    account.refreshGate = null;
    await tester.tap(bolt);
    await tester.pumpAndSettle();
    expect(account.refreshCalls, 2);
  });

  testWidgets('network error shows retry copy while refreshing', (
    tester,
  ) async {
    final account = _AuthAccountController();
    final gate = Completer<void>();
    account.refreshGate = gate;
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, _) async =>
          throw const GvboardApiException('offline'),
    );

    expect(find.text('GVBoard'), findsOneWidget);
    expect(
      find.text('Please enter your full email address in the current state'),
      findsOneWidget,
    );
    expect(
      find.text('Configuration incomplete — you can still try to continue'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pump();
    expect(account.refreshCalls, 1);
    expect(find.text('Reconnecting…'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting…'), findsNothing);
    expect(
      find.text('Please enter your full email address in the current state'),
      findsOneWidget,
    );
    expect(
      find.text('Configuration incomplete — you can still try to continue'),
      findsOneWidget,
    );
  });

  testWidgets('a healthy connection can still trigger a manual refresh', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
    );

    expect(find.text('GVBoard'), findsOneWidget);
    expect(find.text('Welcome to GVBoard'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pumpAndSettle();
    expect(account.refreshCalls, 1);
    expect(find.text('Reconnecting…'), findsNothing);
    expect(find.text('Welcome to GVBoard'), findsOneWidget);
  });

  testWidgets('mode cards stay in one row with large text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pumpAuth(tester, _AuthAccountController());

    final login = tester.getRect(find.byKey(const ValueKey('auth-mode-login')));
    final register = tester.getRect(
      find.byKey(const ValueKey('auth-mode-register')),
    );
    final reset = tester.getRect(find.byKey(const ValueKey('auth-mode-reset')));
    expect(login.top, closeTo(register.top, 0.01));
    expect(register.top, closeTo(reset.top, 0.01));
    expect(login.width, closeTo(register.width, 0.01));
    expect(register.width, closeTo(reset.width, 0.01));
    expect(login.right, lessThan(register.left));
    expect(register.right, lessThan(reset.left));
    expect(tester.takeException(), isNull);
  });

  test(
    'refreshOss shares one in-flight round and resets after it ends',
    () async {
      final repository = _FakeOssRepository();
      final gate = Completer<List<OssConfig>>();
      repository.gate = gate;
      final controller = AccountController(ossRepository: repository);
      addTearDown(controller.dispose);

      final first = controller.refreshOss();
      final second = controller.refreshOss();
      expect(repository.calls, 1);

      gate.complete([_testConfig()]);
      await Future.wait([first, second]);
      expect(repository.calls, 1);

      repository.gate = null;
      await controller.refreshOss();
      expect(repository.calls, 2);
    },
  );
  testWidgets('shows live login stages and final failure details', (
    tester,
  ) async {
    final account = _AuthAccountController(
      loginError: const GvboardApiException('邮箱或密码错误', statusCode: 400),
    );
    await _pumpAuth(tester, account);

    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    final signInButton = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(signInButton);
    await tester.tap(signInButton);
    await tester.pumpAndSettle();

    expect(find.text('Sign in failed: 邮箱或密码错误'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auth-activity-toggle')));
    await tester.pumpAndSettle();
    expect(
      find.text('Connecting to sign-in endpoint (line 1/1)'),
      findsOneWidget,
    );
    expect(
      find.text('Verifying email and password (line 1/1)'),
      findsOneWidget,
    );
  });

  testWidgets('shows API line failover and loads suffixes from second line', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, onActivity) async {
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteAttempt,
            attempt: 1,
            total: 2,
            endpoint: 'api1.example.com',
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteFailureRetryNext,
            attempt: 1,
            total: 2,
            endpoint: 'api1.example.com',
            failure: AuthFailureInfo(
              kind: AuthFailureKind.http,
              statusCode: 404,
            ),
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteAttempt,
            attempt: 2,
            total: 2,
            endpoint: 'api2.example.com',
            apiId: 'api2',
          ),
        );
        return (
          suffixes: const ['example.com'],
          emailCode: false,
          inviteRequired: false,
          closed: false,
          captchaKey: '',
        );
      },
    );

    expect(find.text('Site settings loaded'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auth-activity-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Loading site settings (line 1/2)'), findsOneWidget);
    expect(find.text('Trying next line (returned HTTP 404)'), findsOneWidget);
    expect(find.text('Loading site settings (line 2/2)'), findsOneWidget);
    expect(find.text('@example.com'), findsOneWidget);
    expect(account.preferredApiIdFor('test'), 'api2');
  });

  testWidgets('full email login remains available when site settings fail', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, _) async =>
          throw const GvboardApiException('offline'),
    );

    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    final signInButton = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(signInButton);
    await tester.tap(signInButton);
    await tester.pumpAndSettle();

    expect(account.calls, ['login:user@example.com:password123']);
    expect(find.text('Sign in successful'), findsOneWidget);
  });

  testWidgets('register remains available when site settings fail', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, _) async =>
          throw const GvboardApiException('offline'),
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('auth-mode-register')),
    );
    await tester.tap(find.byKey(const ValueKey('auth-mode-register')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    final registerButton = find.widgetWithText(FilledButton, 'Register');
    expect(tester.widget<FilledButton>(registerButton).onPressed, isNotNull);
    await tester.ensureVisible(registerButton);
    await tester.tap(registerButton);
    await tester.pumpAndSettle();

    expect(account.calls, ['register:user@example.com:password123']);
  });

  testWidgets('register remains clickable when registration is closed', (
    tester,
  ) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, _) async => (
        suffixes: const ['example.com'],
        emailCode: false,
        inviteRequired: false,
        closed: true,
        captchaKey: '',
      ),
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('auth-mode-register')),
    );
    await tester.tap(find.byKey(const ValueKey('auth-mode-register')));
    await tester.pumpAndSettle();

    expect(find.text('Registration is closed'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password123');
    final registerButton = find.widgetWithText(FilledButton, 'Register');
    expect(tester.widget<FilledButton>(registerButton).onPressed, isNotNull);
    await tester.ensureVisible(registerButton);
    await tester.tap(registerButton);
    await tester.pumpAndSettle();

    expect(account.calls, ['register:user@example.com:password123']);
  });

  testWidgets(
    'manual refresh loads site settings with refreshed remote config',
    (tester) async {
      final account = _AuthAccountController();
      final fallback = OssConfig.fromJson({
        'schema_version': 1,
        'oss_id': 'com.follow.gvboard.fallback',
        'brand': {'name': 'GVBoard'},
        'apis': [
          {'id': 'fallback-api', 'base_url': 'https://fallback.example.com'},
        ],
      });
      final remote = OssConfig.fromJson({
        'schema_version': 1,
        'oss_id': 'remote',
        'brand': {'name': 'GVBoard'},
        'apis': [
          {'id': 'remote-api', 'base_url': 'https://remote.example.com'},
        ],
      });
      account.refreshedConfig = remote;
      final loadedOssIds = <String>[];
      await _pumpAuth(
        tester,
        account,
        state: AccountState(
          status: AccountStatus.unauthenticated,
          oss: fallback,
        ),
        settingsLoader: (config, onActivity) async {
          loadedOssIds.add(config.ossId);
          if (config.ossId != 'remote') {
            throw const GvboardApiException('offline');
          }
          onActivity(
            const AuthActivity(
              phase: AuthActivityPhase.site,
              type: AuthActivityType.siteAttempt,
              attempt: 1,
              total: 1,
              apiId: 'remote-api',
            ),
          );
          return (
            suffixes: const ['remote.example'],
            emailCode: false,
            inviteRequired: false,
            closed: false,
            captchaKey: '',
          );
        },
      );

      await tester.tap(find.byTooltip('Refresh connection'));
      await tester.pumpAndSettle();

      expect(loadedOssIds, ['com.follow.gvboard.fallback', 'remote']);
      expect(account.preferredApiIdFor('remote'), 'remote-api');
      expect(find.text('@remote.example'), findsOneWidget);
    },
  );
  testWidgets(
    'shows network unavailable when remote OSS, site API and website all fail',
    (tester) async {
      final account = _AuthAccountController();
      account.refreshActivities = const [
        AuthActivity(
          phase: AuthActivityPhase.oss,
          type: AuthActivityType.ossRemoteFailed,
          failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
        ),
      ];
      Future<AuthSettings> failingLoader(
        OssConfig config,
        AuthActivityCallback onActivity,
      ) async {
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteAttempt,
            attempt: 1,
            total: 1,
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteFailureTerminal,
            attempt: 1,
            total: 1,
            failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteAttempt,
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteInvalid,
            failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
          ),
        );
        throw const GvboardApiException('offline');
      }

      await _pumpAuth(
        tester,
        account,
        state: AccountState(
          status: AccountStatus.unauthenticated,
          oss: _testConfig(),
        ),
        settingsLoader: failingLoader,
      );

      expect(find.text('Network unavailable'), findsNothing);
      expect(
        find.text('Tap the lightning button above to refresh'),
        findsNothing,
      );

      await tester.tap(find.byTooltip('Refresh connection'));
      await tester.pumpAndSettle();

      expect(find.text('Network unavailable'), findsOneWidget);
      expect(
        find.text('Tap the lightning button above to refresh'),
        findsOneWidget,
      );
    },
  );

  testWidgets('a successful refresh clears the network unavailable state', (
    tester,
  ) async {
    final account = _AuthAccountController();
    account.refreshActivities = const [
      AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossRemoteFailed,
      ),
    ];
    var failSettings = true;
    Future<AuthSettings> loader(
      OssConfig config,
      AuthActivityCallback onActivity,
    ) async {
      if (failSettings) {
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteFailureTerminal,
            attempt: 1,
            total: 1,
            failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteMissing,
          ),
        );
        throw const GvboardApiException('offline');
      }
      return (
        suffixes: const ['example.com'],
        emailCode: false,
        inviteRequired: false,
        closed: false,
        captchaKey: '',
      );
    }

    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: loader,
    );
    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pumpAndSettle();
    expect(find.text('Network unavailable'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );

    account.refreshActivities = const [
      AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossRemoteSuccess,
        attempt: 1,
        total: 1,
      ),
    ];
    failSettings = false;
    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pumpAndSettle();

    expect(find.text('Network unavailable'), findsNothing);
    expect(find.text('Welcome to GVBoard'), findsOneWidget);
  });

  testWidgets('existing remote OSS failure counts in the current detection', (
    tester,
  ) async {
    final account = _AuthAccountController();
    account.authLog.add(
      const AuthActivity(
        phase: AuthActivityPhase.oss,
        type: AuthActivityType.ossRemoteFailed,
        failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
      ),
    );
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
      settingsLoader: (_, onActivity) async {
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteFailureTerminal,
            attempt: 1,
            total: 1,
            failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
          ),
        );
        onActivity(
          const AuthActivity(
            phase: AuthActivityPhase.site,
            type: AuthActivityType.siteWebsiteInvalid,
            failure: AuthFailureInfo(kind: AuthFailureKind.timeout),
          ),
        );
        throw const GvboardApiException('offline');
      },
    );

    expect(find.text('Network unavailable'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );
  });
}
