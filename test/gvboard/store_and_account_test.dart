import 'dart:async';

import 'package:gvboard/account/account.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/oss/oss.dart';
import 'package:gvboard/providers/account.dart';
import 'package:gvboard/pages/auth.dart';
import 'package:gvboard/views/account.dart';
import 'package:gvboard/views/account_knowledge.dart';
import 'package:gvboard/views/account_tickets.dart';
import 'package:gvboard/views/store.dart';
import 'package:gvboard/views/store_intent.dart';
import 'package:gvboard/views/store_orders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../helpers/preferences.dart';
import '../helpers/test_app.dart';

/// 与真实面板无关的最小 OSS 配置，供账号页拼邀请链接与读返佣模式。
const _ossConfig = OssConfig(
  schemaVersion: 1,
  ossId: 'demo',
  brand: OssBrand(name: 'GVBoard'),
  apis: [OssApiEndpoint(id: 'main', baseUrl: 'https://demo.example.com')],
  customerService: OssCustomerService(type: 'web', url: ''),
  offline: OssOfflinePolicy(enabled: false, maxDays: 7),
  clientUpdate: OssClientUpdate(
    latestVersion: '1.0.0',
    minimumVersion: '1.0.0',
    updateUrl: '',
    releaseNotes: '',
  ),
  network: OssNetworkPolicy(apiTimeoutSeconds: 10, apiRetryCount: 2),
);

class _Api extends Mock implements GvboardApi {}

GvboardTicket _ticket({
  required int id,
  int status = 0,
  int replyStatus = 0,
  List<GvboardTicketMessage> messages = const [],
}) => GvboardTicket(
  id: id,
  subject: '无法连接',
  level: 1,
  status: status,
  replyStatus: replyStatus,
  createdAt: 1700000000,
  updatedAt: 1700000000,
  messages: messages,
);

class _Account extends AccountController {
  _Account(this.api, {this.status = AccountStatus.online, this.user}) {
    value = AccountState(status: status, user: user);
  }

  @override
  final GvboardApi api;

  final AccountStatus status;

  /// 非空时账户卡有用户信息（邮箱/余额），并会拉取 dashboardStat。
  final GvboardUserInfo? user;
}

Future<void> _pump(
  WidgetTester tester,
  _Account account,
  Widget child, {
  bool registerDispose = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(415, 680);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if (registerDispose) {
    addTearDown(account.dispose);
  }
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
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.orders).thenAnswer((_) async => []);
      when(api.subscriptions).thenAnswer((_) async => []);
      when(api.invite).thenAnswer(
        (_) async => GvboardInviteOverview.fromJson(const {
          'codes': [
            {'code': 'DEMO1234', 'pv': 5},
          ],
          'stat': {
            'invitees': 3,
            'total_commission': 1234,
            'pending_commission': 120,
            'commission_rate': 30,
            'commission_balance': 800,
          },
        }),
      );
      when(api.plans).thenAnswer((_) async => []);
      when(() => api.commissions()).thenAnswer((_) async => []);
      await _pump(tester, _Account(api), const AccountView());
      verifyNever(api.orders);
      verifyNever(api.subscriptions);
      // 邀请区默认展开：在线时立即加载邀请概览与套餐价；佣金明细收进弹层，
      // 打开页面时不应请求。
      verify(api.invite).called(1);
      verify(api.plans).called(1);
      verifyNever(() => api.commissions());
      // 订单记录入口已移除：订单只在商店页拉取，账号页不再出现。
      expect(find.text('订单记录'), findsNothing);
      expect(find.text('账号安全'), findsNothing);
      expect(find.text('登录记录'), findsNothing);
      // 套餐与订阅区已并入账户卡片，不再单独成区。
      expect(find.text('套餐与订阅'), findsNothing);
      // 已有邀请码时不应重复生成；链接卡自动用第一个码拼出完整链接。
      // 测试环境未注入 CLIENT_WEBSITE_URL（branding.yaml 缺省），
      // OSS invite_url 也为空 → 按优先级 3 显示裸邀请码。
      verifyNever(() => api.generateInviteCode());
      expect(find.text('DEMO1234'), findsOneWidget);
      expect(find.text('复制邀请码'), findsOneWidget);
      // 邀请区变长后"修改密码"磁贴滚出视口，懒加载列表需要滚动到目标处再断言。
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

  testWidgets('account page generates an invite code when none exists', (
    tester,
  ) async {
    await mockPreferences();
    final api = _Api();
    when(() => api.config).thenReturn(_ossConfig);
    when(api.plans).thenAnswer((_) async => []);
    var inviteCalls = 0;
    when(api.invite).thenAnswer((_) async {
      inviteCalls += 1;
      return inviteCalls == 1
          ? GvboardInviteOverview.fromJson(const {})
          : GvboardInviteOverview.fromJson(const {
              'codes': [
                {'code': 'NEWCODE', 'pv': 0},
              ],
            });
    });
    when(
      () => api.generateInviteCode(),
    ).thenAnswer((_) async => {'code': 'NEWCODE'});
    await _pump(tester, _Account(api), const AccountView());
    // 无码时自动生成一个并重新拉取概览；邀请链接自动用第一个码
    //（测试环境无 branding website_url → 裸邀请码）。
    expect(inviteCalls, 2);
    verify(() => api.generateInviteCode()).called(1);
    expect(find.text('NEWCODE'), findsOneWidget);
  });

  group('账号页缓存离线显示', () {
    GvboardInviteOverview overviewWith(String code) =>
        GvboardInviteOverview.fromJson({
          'codes': [
            {'code': code, 'pv': 5},
          ],
          'stat': {
            'invitees': 3,
            'total_commission': 1234,
            'pending_commission': 120,
            'commission_rate': 30,
            'commission_balance': 800,
          },
        });

    testWidgets('重新打开账号页时用缓存直接渲染，不再重新拉取', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.plans).thenAnswer((_) async => []);
      var inviteCalls = 0;
      when(api.invite).thenAnswer((_) {
        inviteCalls += 1;
        return Future.value(overviewWith('DEMO1234'));
      });
      final account = _Account(api);
      await _pump(tester, account, const AccountView());
      expect(inviteCalls, 1);
      // 卸载再重新挂载，模拟切走再切回账号页。
      await tester.pumpWidget(const SizedBox.shrink());
      await _pump(tester, account, const AccountView(), registerDispose: false);
      await tester.pumpAndSettle();
      // 缓存命中：不发起第二次拉取，数据直接可见。
      expect(inviteCalls, 1);
      expect(find.text('DEMO1234'), findsOneWidget);
    });

    testWidgets('页面切走后完成的拉取也要落盘缓存', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.plans).thenAnswer((_) async => []);
      final inviteGate = Completer<GvboardInviteOverview>();
      var inviteCalls = 0;
      when(api.invite).thenAnswer((_) {
        inviteCalls += 1;
        return inviteGate.future;
      });
      final account = _Account(api);
      await _pump(tester, account, const AccountView());
      // 拉取还在途中就把页面卸载（切走）。
      await tester.pumpWidget(const SizedBox.shrink());
      inviteGate.complete(overviewWith('DEMO1234'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // 重新打开：应读到刚落盘的缓存，不重新拉取。
      await _pump(tester, account, const AccountView(), registerDispose: false);
      await tester.pumpAndSettle();
      expect(inviteCalls, 1);
      expect(find.text('DEMO1234'), findsOneWidget);
    });

    testWidgets('离线时用缓存渲染邀请区，而不是隐藏', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.plans).thenAnswer((_) async => []);
      await AccountPageCache.save(
        'demo',
        AccountPageSnapshot(
          overview: overviewWith('DEMO1234'),
          plans: const [],
          savedAt: DateTime.now(),
        ),
      );
      await _pump(
        tester,
        _Account(api, status: AccountStatus.offline),
        const AccountView(),
      );
      // 离线：不拉取，但缓存的邀请内容要可见。
      verifyNever(api.invite);
      expect(find.text('邀请好友，躺着赚佣金'), findsOneWidget);
      expect(find.text('DEMO1234'), findsOneWidget);
    });
  });

  group('佣金概览可用格切换', () {
    GvboardInviteOverview overviewWithBalance(int commissionBalance) =>
        GvboardInviteOverview.fromJson({
          'codes': [
            {'code': 'DEMO1234', 'pv': 5},
          ],
          'stat': {
            'invitees': 3,
            'total_commission': 1234,
            'pending_commission': 120,
            'commission_rate': 30,
            'commission_balance': commissionBalance,
          },
        });

    Future<void> pumpOverview(
      WidgetTester tester, {
      required int commissionBalance,
      required int userBalance,
    }) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.config).thenReturn(_ossConfig);
      when(api.plans).thenAnswer((_) async => []);
      when(
        api.invite,
      ).thenAnswer((_) async => overviewWithBalance(commissionBalance));
      when(api.userStat).thenAnswer(
        (_) async => const GvboardUserStat(
          pendingOrders: 0,
          openTickets: 0,
          invitees: 3,
        ),
      );
      final account = _Account(
        api,
        user: GvboardUserInfo(
          id: 1,
          email: 'user@example.com',
          balance: userBalance,
          commissionBalance: 0,
          subscriptionLimit: 0,
          createdAt: 0,
        ),
      );
      await _pump(tester, account, const AccountView());
    }

    testWidgets('佣金为 0 且余额非 0 时显示可用余额', (tester) async {
      await pumpOverview(tester, commissionBalance: 0, userBalance: 500);
      expect(find.text('可用余额'), findsOneWidget);
      // 金额至少出现在概览格里（账户卡余额可能同额显示第二份）。
      expect(find.text('¥5.00'), findsAtLeastNWidgets(1));
      expect(find.text('可用佣金'), findsNothing);
    });

    testWidgets('佣金与余额都为 0 时保持可用佣金', (tester) async {
      await pumpOverview(tester, commissionBalance: 0, userBalance: 0);
      expect(find.text('可用佣金'), findsOneWidget);
      expect(find.text('¥0.00'), findsAtLeastNWidgets(1));
      expect(find.text('可用余额'), findsNothing);
    });

    testWidgets('佣金非 0 时始终显示可用佣金', (tester) async {
      await pumpOverview(tester, commissionBalance: 800, userBalance: 500);
      expect(find.text('可用佣金'), findsOneWidget);
      expect(find.text('¥8.00'), findsAtLeastNWidgets(1));
      expect(find.text('可用余额'), findsNothing);
    });
  });

  group('发起工单', () {
    void mockBasics(_Api api) {
      when(() => api.config).thenReturn(_ossConfig);
      when(api.plans).thenAnswer((_) async => []);
      when(api.invite).thenAnswer(
        (_) async => GvboardInviteOverview.fromJson(const {
          'codes': [
            {'code': 'DEMO1234', 'pv': 5},
          ],
          'stat': {
            'invitees': 3,
            'total_commission': 1234,
            'pending_commission': 120,
            'commission_rate': 30,
            'commission_balance': 0,
          },
        }),
      );
    }

    void mockCreate(_Api api) {
      when(
        () => api.createTicket(
          subject: any(named: 'subject'),
          level: any(named: 'level'),
          message: any(named: 'message'),
        ),
      ).thenAnswer((_) async => _ticket(id: 7));
    }

    testWidgets('无未关闭工单时点发起工单直接弹创建表单并提交', (tester) async {
      await mockPreferences();
      final api = _Api();
      mockBasics(api);
      when(api.tickets).thenAnswer((_) async => <GvboardTicket>[]);
      mockCreate(api);
      await _pump(tester, _Account(api), const AccountView());
      // 账号页很长，调高视口让"发起工单"磁贴进入可点区域。
      tester.view.physicalSize = const Size(415, 1600);
      await tester.pump();
      await tester.tap(find.text('发起工单'));
      await tester.pumpAndSettle();
      expect(find.text('主题'), findsOneWidget);
      expect(find.text('优先级'), findsOneWidget);
      // 内容是多行输入框，以提示文案定位。
      expect(find.text('详细描述问题与期望的处理方式'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '无法连接');
      await tester.enterText(find.byType(TextField).last, '请帮忙看看');
      await tester.tap(find.byTooltip('提交'));
      await tester.pumpAndSettle();
      verify(
        () => api.createTicket(subject: '无法连接', level: 1, message: '请帮忙看看'),
      ).called(1);
      // 表单已关闭，回到账号页。
      expect(find.text('优先级'), findsNothing);
    });

    testWidgets('已有未关闭工单时点发起工单进工单列表页', (tester) async {
      await mockPreferences();
      final api = _Api();
      mockBasics(api);
      when(api.tickets).thenAnswer((_) async => [_ticket(id: 7)]);
      await _pump(tester, _Account(api), const AccountView());
      // 账号页很长，调高视口让"发起工单"磁贴进入可点区域。
      tester.view.physicalSize = const Size(415, 1600);
      await tester.pump();
      await tester.tap(find.text('发起工单'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountTicketsPage), findsOneWidget);
      expect(find.text('无法连接'), findsOneWidget);
      expect(find.text('待客服回复'), findsOneWidget);
      expect(find.text('中'), findsOneWidget);
    });

    testWidgets('工单列表空状态可直接发起工单', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(api.tickets).thenAnswer((_) async => <GvboardTicket>[]);
      mockCreate(api);
      await _pump(tester, _Account(api), AccountTicketsPage(api: api));
      expect(find.text('暂无工单'), findsOneWidget);
      await tester.tap(find.text('发起工单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '无法连接');
      await tester.enterText(find.byType(TextField).last, '请帮忙看看');
      await tester.tap(find.byTooltip('提交'));
      await tester.pumpAndSettle();
      verify(
        () => api.createTicket(subject: '无法连接', level: 1, message: '请帮忙看看'),
      ).called(1);
    });

    testWidgets('查看教程磁贴进教程页并渲染分类', (tester) async {
      await mockPreferences();
      final api = _Api();
      mockBasics(api);
      when(api.knowledge).thenAnswer(
        (_) async => [
          const GvboardKnowledgeCategory(
            category: '新手入门',
            articles: [
              GvboardKnowledgeArticleSummary(
                id: 1,
                category: '新手入门',
                title: '快速上手',
                updatedAt: 1700000000,
              ),
            ],
          ),
        ],
      );
      await _pump(tester, _Account(api), const AccountView());
      tester.view.physicalSize = const Size(415, 1600);
      await tester.pump();
      await tester.tap(find.text('查看教程'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountKnowledgePage), findsOneWidget);
      expect(find.text('新手入门'), findsOneWidget);
      expect(find.text('快速上手'), findsOneWidget);
    });

    testWidgets('快速连点发起工单只开一个弹层', (tester) async {
      await mockPreferences();
      final api = _Api();
      mockBasics(api);
      when(api.tickets).thenAnswer((_) async => <GvboardTicket>[]);
      mockCreate(api);
      await _pump(tester, _Account(api), const AccountView());
      tester.view.physicalSize = const Size(415, 1600);
      await tester.pump();
      // 防抖在查工单列表之前生效：连点只有第一次真正发起流程。
      await tester.tap(find.text('发起工单'));
      await tester.tap(find.text('发起工单'));
      await tester.tap(find.text('发起工单'));
      await tester.pumpAndSettle();
      verify(api.tickets).called(1);
      // 只有一个创建弹层：主题行与内容框合计两个输入框（叠三层会是六个）。
      expect(find.byType(TextField), findsNWidgets(2));
    });

    testWidgets('工单详情快速连点回复只开一个弹层', (tester) async {
      await mockPreferences();
      final api = _Api();
      when(() => api.ticket(7)).thenAnswer(
        (_) async => _ticket(
          id: 7,
          messages: [
            const GvboardTicketMessage(
              id: 11,
              message: '请帮忙看看',
              createdAt: 1700000050,
              isMe: true,
            ),
          ],
        ),
      );
      when(
        () => api.replyTicket(7, message: any(named: 'message')),
      ).thenAnswer((_) async {});
      await _pump(
        tester,
        _Account(api),
        AccountTicketDetailPage(api: api, ticketId: 7),
      );
      await tester.tap(find.byTooltip('回复'));
      await tester.tap(find.byTooltip('回复'));
      await tester.pumpAndSettle();
      // 只弹一层：唯一的多行输入框可见。
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('工单详情可回复并刷新出新消息', (tester) async {
      await mockPreferences();
      final api = _Api();
      var replied = false;
      when(() => api.ticket(7)).thenAnswer(
        (_) async => _ticket(
          id: 7,
          replyStatus: 0,
          messages: [
            const GvboardTicketMessage(
              id: 11,
              message: '请帮忙看看',
              createdAt: 1700000050,
              isMe: true,
            ),
            if (replied)
              const GvboardTicketMessage(
                id: 12,
                message: '好的，正在排查',
                createdAt: 1700000100,
              ),
          ],
        ),
      );
      when(() => api.replyTicket(7, message: any(named: 'message'))).thenAnswer(
        (_) async {
          replied = true;
        },
      );
      await _pump(
        tester,
        _Account(api),
        AccountTicketDetailPage(api: api, ticketId: 7),
      );
      expect(find.text('请帮忙看看'), findsOneWidget);
      await tester.tap(find.byTooltip('回复'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '补充信息');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      verify(() => api.replyTicket(7, message: '补充信息')).called(1);
      expect(find.text('好的，正在排查'), findsOneWidget);
    });

    testWidgets('关闭工单需确认，关闭后不能再回复', (tester) async {
      await mockPreferences();
      final api = _Api();
      var closed = false;
      when(() => api.ticket(7)).thenAnswer(
        (_) async => _ticket(
          id: 7,
          status: closed ? 1 : 0,
          replyStatus: 1,
          messages: [
            const GvboardTicketMessage(
              id: 11,
              message: '请帮忙看看',
              createdAt: 1700000050,
              isMe: true,
            ),
          ],
        ),
      );
      when(() => api.closeTicket(7)).thenAnswer((_) async {
        closed = true;
      });
      await _pump(
        tester,
        _Account(api),
        AccountTicketDetailPage(api: api, ticketId: 7),
      );
      await tester.tap(find.byTooltip('关闭工单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      verify(() => api.closeTicket(7)).called(1);
      expect(find.byTooltip('回复'), findsNothing);
      expect(find.byTooltip('关闭工单'), findsNothing);
    });

    test('工单错误映射为中文提示', () {
      expect(
        ticketErrorText(
          const GvboardApiException(
            'There are other unresolved tickets',
            statusCode: 400,
          ),
        ),
        '还有未关闭的工单，请先等待客服回复或关闭现有工单',
      );
      expect(
        ticketErrorText(
          const GvboardApiException(
            'Please wait for the technical enginneer to reply',
            statusCode: 400,
          ),
        ),
        '已提交，请等待客服回复后再继续发送',
      );
      expect(
        ticketErrorText(const GvboardApiException('未知错误', statusCode: 500)),
        '未知错误',
      );
    });
  });
}
