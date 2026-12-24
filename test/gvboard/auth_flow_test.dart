import 'dart:async';

import 'package:fl_clash/account/account.dart';
import 'package:fl_clash/gvboard/gvboard.dart';
import 'package:fl_clash/oss/oss.dart';
import 'package:fl_clash/pages/auth.dart';
import 'package:fl_clash/providers/account.dart';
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

  @override
  Future<void> refreshOss() async {
    refreshCalls++;
    final gate = refreshGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> login(String email, String password) async {
    calls.add('login:$email:$password');
    final error = loginError;
    if (error != null) {
      value = AccountState(
        status: AccountStatus.unauthenticated,
        error: '$error',
      );
      throw error;
    }
  }

  @override
  Future<void> sendEmailCode(String email, String scene) async {
    calls.add('send:$scene:$email');
    final error = sendCodeError;
    if (error != null) throw error;
  }

  @override
  Future<void> resetPassword({
    required String email,
    required String password,
    required String code,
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
  Future<List<OssConfig>> refreshBundled() async {
    calls++;
    final current = gate;
    if (current != null) return current.future;
    return [_testConfig()];
  }
}

OssConfig _testConfig() => OssConfig.fromJson({
  'schema_version': 1,
  'oss_id': 'test',
  'brand': {'name': 'FlClash'},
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

Future<AuthSettings> _okAuthSettings(OssConfig config) async => (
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

    expect(find.text('No configuration'), findsNWidgets(2));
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
    expect(find.text('No configuration'), findsNWidgets(2));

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
      settingsLoader: (_) async => throw const GvboardApiException('offline'),
    );

    expect(find.text('Network error'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pump();
    expect(account.refreshCalls, 1);
    expect(find.text('Network error'), findsOneWidget);
    expect(find.text('Reconnecting…'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Network error'), findsOneWidget);
    expect(
      find.text('Tap the lightning button above to refresh'),
      findsOneWidget,
    );
  });

  testWidgets('a healthy connection ignores refresh taps', (tester) async {
    final account = _AuthAccountController();
    await _pumpAuth(
      tester,
      account,
      state: AccountState(
        status: AccountStatus.unauthenticated,
        oss: _testConfig(),
      ),
    );

    expect(find.text('FlClash'), findsOneWidget);
    expect(find.text('Welcome to FlClash'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh connection'));
    await tester.pumpAndSettle();
    expect(account.refreshCalls, 0);
    expect(find.text('Reconnecting…'), findsNothing);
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
}
