import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/providers/account.dart';
import 'package:gvboard/pages/auth.dart';
import 'package:gvboard/views/account.dart';
import 'package:gvboard/views/store.dart';
import 'package:gvboard/views/store_intent.dart';
import 'package:gvboard/views/store_orders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../helpers/test_app.dart';

class _Api extends Mock implements GvboardApi {}

class _Account extends AccountController {
  _Account(this.api) {
    value = const AccountState(status: AccountStatus.online);
  }

  @override
  final GvboardApi api;
}

Future<void> _pump(WidgetTester tester, _Account account, Widget child) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(415, 680);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(account.dispose);
  await tester.pumpWidget(
    TestApp(
      overrides: [accountProvider.overrideWithValue(account)],
      child: child,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('auth toolbar and recovery form fit the reference phone width', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _pump(
      tester,
      _Account(_Api()),
      const AuthPage(
        state: AccountState(status: AccountStatus.unauthenticated),
      ),
    );
    expect(find.byTooltip('Language'), findsOneWidget);
    expect(find.text('Website'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auth-mode-reset')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Reset password'), findsOneWidget);
    expect(find.text('Email code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling a pending order refreshes its detail', (
    tester,
  ) async {
    final api = _Api();
    var cancelled = false;
    when(() => api.order('demo')).thenAnswer(
      (_) async => {'trade_no': 'demo', 'status': cancelled ? 2 : 0},
    );
    when(() => api.cancelOrder('demo')).thenAnswer((_) async {
      cancelled = true;
    });
    await _pump(
      tester,
      _Account(api),
      StoreOrderDetail(api: api, tradeNo: 'demo'),
    );
    await tester.ensureVisible(find.text('取消订单'));
    await tester.tap(find.text('取消订单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();
    expect(find.text('已取消'), findsOneWidget);
    expect(find.text('取消订单'), findsNothing);
    verify(() => api.cancelOrder('demo')).called(1);
  });
  testWidgets('plan card renders HTML and opens its own purchase sheet', (
    tester,
  ) async {
    final api = _Api();
    when(api.plans).thenAnswer(
      (_) async => [
        {
          'id': 1,
          'name': 'Demo',
          'month_price': 1200,
          'transfer_enable': 298,
          'content': '<strong>高速通道</strong><br>\n流畅播放',
        },
      ],
    );
    when(api.subscriptions).thenAnswer((_) async => []);
    await _pump(tester, _Account(api), const StoreView());
    expect(find.textContaining('高速通道', findRichText: true), findsOneWidget);
    expect(find.textContaining('流畅播放', findRichText: true), findsOneWidget);
    final descriptions = tester
        .widgetList<Text>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.textSpan != null &&
                (widget.textSpan!.toPlainText().contains('高速通道') ||
                    widget.textSpan!.toPlainText().contains('流畅播放')),
          ),
        )
        .toList();
    expect(descriptions, hasLength(2));
    expect(descriptions.first.textSpan!.toPlainText(), '高速通道');
    expect(descriptions.last.textSpan!.toPlainText(), '流畅播放');
    expect(descriptions.first.style!.height, 20 / 15);
    expect(descriptions.last.style!.height, 20 / 15);
    verifyNever(api.subscriptions);
    await tester.tap(find.text('购买'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('订阅目标')).dy,
      lessThan(tester.getTopLeft(find.text('选择周期')).dy),
    );
    verify(api.subscriptions).called(1);
  });

  testWidgets('store header shows shortcuts without the page title', (
    tester,
  ) async {
    final api = _Api();
    when(api.plans).thenAnswer((_) async => []);
    when(api.orders).thenAnswer((_) async => []);
    await _pump(tester, _Account(api), const StoreView());
    expect(find.text('商店'), findsNothing);
    expect(find.text('官网'), findsOneWidget);
    expect(find.text('客服'), findsOneWidget);
    expect(find.text('订单'), findsOneWidget);
    expect(find.text('订单记录'), findsNothing);
    await tester.tap(find.text('订单'));
    await tester.pumpAndSettle();
    expect(find.byType(StoreOrdersPage), findsOneWidget);
  });

  testWidgets('renew intent opens the current plan purchase sheet', (
    tester,
  ) async {
    addTearDown(() => storeRenewIntent.value = null);
    final api = _Api();
    when(api.plans).thenAnswer(
      (_) async => [
        {'id': 1, 'name': 'Demo', 'month_price': 1200, 'renew': 1},
      ],
    );
    when(api.subscriptions).thenAnswer(
      (_) async => [
        const GvboardSubscription(
          id: 5,
          planId: 1,
          planName: 'Demo',
          name: 'Primary',
          isPrimary: true,
          transferEnable: 1024,
          upload: 0,
          download: 0,
          deviceLimit: 3,
          speedLimit: null,
          expiredAt: null,
          aliveIp: 1,
          subscribeUrl: 'https://example.com/sub',
          banned: false,
          allowNewPeriod: true,
        ),
      ],
    );
    storeRenewIntent.value = const StoreRenewIntent(
      planId: 1,
      subscriptionId: 5,
    );
    await _pump(tester, _Account(api), const StoreView());
    await tester.pumpAndSettle();
    expect(find.text('选择周期'), findsOneWidget);
    verify(api.subscriptions).called(1);
  });

  testWidgets(
    'account support keeps password change without security sections',
    (tester) async {
      final api = _Api();
      when(api.orders).thenAnswer((_) async => []);
      when(api.subscriptions).thenAnswer((_) async => []);
      when(
        api.invite,
      ).thenAnswer((_) async => GvboardInviteOverview.fromJson({}));
      when(api.plans).thenAnswer((_) async => []);
      when(() => api.commissions()).thenAnswer((_) async => []);
      await _pump(tester, _Account(api), const AccountView());
      verifyNever(api.orders);
      verifyNever(api.subscriptions);
      // 邀请区默认展开：在线时立即加载邀请概览、套餐价与佣金明细。
      verify(api.invite).called(1);
      verify(api.plans).called(1);
      verify(() => api.commissions()).called(1);
      // 订单记录入口已移除：订单只在商店页拉取，账号页不再出现。
      expect(find.text('订单记录'), findsNothing);
      expect(find.text('账号安全'), findsNothing);
      expect(find.text('登录记录'), findsNothing);
      // 邀请区变长后"支持"区滚出视口，懒加载列表需要滚动到目标处再断言。
      await tester.dragUntilVisible(
        find.text('修改密码'),
        find.byType(ListView).first,
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      expect(find.text('修改密码'), findsOneWidget);
      verifyNever(api.orders);
    },
  );
}
