import 'package:gvboard/account/account.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/models/models.dart';
import 'package:gvboard/providers/providers.dart';
import 'package:gvboard/views/dashboard/dedicated_dashboard.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

class _Account extends AccountController {
  _Account(this.items) {
    value = const AccountState(status: AccountStatus.online);
  }

  final List<GvboardSubscription> items;

  @override
  List<GvboardSubscription> get subscriptions => items;

  @override
  GvboardSubscription? get selectedSubscription =>
      items.isEmpty ? null : items.first;

  @override
  Future<List<GvboardSubscription>> fetchSubscriptions() async => items;
}

const _profile = Profile(id: 1, autoUpdateDuration: Duration.zero);

GvboardSubscription _sub({
  int? expiredAt,
  int? resetDay,
  int transfer = 500 * 1024 * 1024 * 1024,
  int used = 0,
  bool banned = false,
}) => GvboardSubscription(
  id: 1,
  planId: 9,
  planName: '尊享年付',
  name: '主订阅',
  isPrimary: true,
  transferEnable: transfer,
  upload: used ~/ 2,
  download: used ~/ 2,
  deviceLimit: 5,
  speedLimit: null,
  expiredAt: expiredAt,
  aliveIp: 1,
  subscribeUrl: 'https://example.com/sub',
  banned: banned,
  allowNewPeriod: true,
  resetDay: resetDay,
);

const _hk = Proxy(name: '香港 01 · IPLC', type: 'Shadowsocks');
const _hk2 = Proxy(name: '香港 02 · BGP', type: 'Shadowsocks');
const _autoGroup = Group(
  type: GroupType.URLTest,
  name: '自动选择',
  all: [_hk, _hk2],
  now: '香港 01 · IPLC',
);
const _fallbackGroup = Group(
  type: GroupType.Fallback,
  name: '故障转移',
  all: [_hk2, _hk],
  now: '香港 02 · BGP',
);
const _group = Group(
  type: GroupType.Selector,
  name: '节点选择',
  all: [
    Proxy(name: '自动选择', type: 'URLTest'),
    Proxy(name: '故障转移', type: 'Fallback'),
    _hk,
    _hk2,
  ],
  now: '自动选择',
);
const _groups = [_group, _autoGroup, _fallbackGroup];

class _RecordingProxiesAction extends ProxiesAction {
  final testedCalls =
      <({String group, List<Proxy> proxies, Duration interval})>[];
  var updates = 0;

  @override
  Future<void> delayTestGroupProxies(
    String groupName,
    List<Proxy> proxies, {
    Duration startInterval = Duration.zero,
  }) async {
    testedCalls.add((
      group: groupName,
      proxies: List.of(proxies),
      interval: startInterval,
    ));
  }

  @override
  Future<void> updateGroups() async {
    updates++;
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Account account, {
  List<Group> groups = _groups,
  Size size = const Size(360, 880),
  EdgeInsets padding = EdgeInsets.zero,
  List<Override> extraOverrides = const [],
  Profile? profile,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(account.dispose);
  await tester.pumpWidget(
    TestApp(
      overrides: [
        ...extraOverrides,
        accountProvider.overrideWithValue(account),
        profilesProvider.overrideWith(
          () => TestProfiles([profile ?? _profile]),
        ),
        groupsProvider.overrideWithValue(groups),
        suspendProvider.overrideWithValue(false),
        runTimeProvider.overrideWithValue(12345000),
      ],
      child: MediaQuery(
        data: MediaQueryData(size: size, padding: padding),
        child: Scaffold(
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: const DedicatedDashboardView(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('renders the unified single-column dashboard without overflow', (
    tester,
  ) async {
    final expiry = DateTime.now().add(const Duration(days: 30));
    final account = _Account([
      _sub(
        expiredAt: expiry.millisecondsSinceEpoch ~/ 1000,
        resetDay: 12,
        used: 172 * 1024 * 1024 * 1024,
      ),
    ]);
    await _pump(tester, account);

    expect(find.text('公告'), findsOneWidget);
    expect(find.text('官网'), findsOneWidget);
    expect(find.text('客服'), findsOneWidget);
    expect(find.text('尊享年付'), findsOneWidget);
    expect(find.text('当前套餐'), findsNothing);
    expect(find.text('流量'), findsNothing);
    expect(find.text('500GB/月'), findsOneWidget);
    expect(find.text('剩余'), findsOneWidget);
    expect(find.text('已用'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('traffic-remaining-value')))
          .data,
      '328',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('traffic-remaining-percent')))
          .data,
      '65.6%',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('traffic-used-value')))
          .data,
      '172',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('traffic-used-percent')))
          .data,
      '34.4%',
    );
    expect(find.text('出站模式'), findsOneWidget);
    expect(find.text('代理模式'), findsOneWidget);
    expect(find.text('规则模式'), findsOneWidget);
    expect(find.text('全局模式'), findsOneWidget);
    expect(find.text('系统代理'), findsOneWidget);
    expect(find.text('虚拟网卡'), findsOneWidget);
    expect(find.text('续费当前套餐'), findsOneWidget);
    expect(find.text('香港 01 · IPLC'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, closeTo(1 - 172 / 500, 0.001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('fits a 360x696 body without scrolling and pins the node bar', (
    tester,
  ) async {
    final account = _Account([
      _sub(
        expiredAt:
            DateTime.now()
                .add(const Duration(days: 30))
                .millisecondsSinceEpoch ~/
            1000,
        resetDay: 12,
        used: 172 * 1024 * 1024 * 1024,
      ),
    ]);
    await _pump(
      tester,
      account,
      size: const Size(360, 696),
      padding: const EdgeInsets.only(top: 24),
    );
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.maxScrollExtent, 0);
    final barRect = tester.getRect(
      find.byKey(const ValueKey('node-floating-bar')),
    );
    expect(barRect.bottom, 696 - 12);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'unlimited plan shows infinity and empty account can open store',
    (tester) async {
      final account = _Account([_sub(expiredAt: null)]);
      await _pump(tester, account);
      expect(find.text('∞'), findsNWidgets(2));
      expect(tester.takeException(), isNull);

      final empty = _Account(const []);
      await _pump(tester, empty);
      expect(find.text('暂无可用套餐'), findsOneWidget);
      expect(find.text('前往商店'), findsOneWidget);
    },
  );

  testWidgets('node picker flattens groups into node rows and pins specials', (
    tester,
  ) async {
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(tester, account);
    await tester.tap(find.text('香港 01 · IPLC'));
    await tester.pumpAndSettle();
    expect(find.text('选择节点'), findsOneWidget);
    expect(find.text('自动选择'), findsWidgets);
    expect(find.text('故障转移'), findsWidgets);
    expect(find.text('香港 01 · IPLC'), findsWidgets);
    final fallbackY = tester.getTopLeft(find.text('故障转移').last).dy;
    final autoY = tester.getTopLeft(find.text('自动选择').last).dy;
    expect(fallbackY, lessThan(autoY));
    expect(tester.takeException(), isNull);
  });

  testWidgets('global mode node picker hides DIRECT and REJECT', (
    tester,
  ) async {
    const globalGroup = Group(
      type: GroupType.Selector,
      name: 'GLOBAL',
      all: [
        Proxy(name: 'DIRECT', type: 'Direct'),
        Proxy(name: 'REJECT', type: 'Reject'),
        _hk,
        _hk2,
      ],
      now: '香港 01 · IPLC',
    );
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(tester, account, groups: const [globalGroup]);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DedicatedDashboardView)),
    );
    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mode: Mode.global));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('node-floating-bar')));
    await tester.pumpAndSettle();

    expect(find.text('选择节点'), findsOneWidget);
    expect(find.text('DIRECT'), findsNothing);
    expect(find.text('REJECT'), findsNothing);
    expect(find.text('香港 01 · IPLC'), findsWidgets);
    expect(find.text('2 个节点'), findsOneWidget);
    expect(
      container.read(groupsProvider).single.all.map((proxy) => proxy.name),
      containsAll(<String>['DIRECT', 'REJECT']),
      reason: 'hiding is frontend-only and leaves the core groups untouched',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('node picker hides subscription info nodes from the list', (
    tester,
  ) async {
    const infoGroup = Group(
      type: GroupType.Selector,
      name: '节点选择',
      all: [
        Proxy(name: '剩余流量：100 GB', type: 'Vmess'),
        Proxy(name: '距离下次重置剩余：12 天', type: 'Vmess'),
        Proxy(name: '套餐到期：2027-01-01', type: 'Vmess'),
        _hk,
      ],
      now: '香港 01 · IPLC',
    );
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(tester, account, groups: const [infoGroup]);

    await tester.tap(find.byKey(const ValueKey('node-floating-bar')));
    await tester.pumpAndSettle();

    expect(find.textContaining('剩余流量'), findsNothing);
    expect(find.textContaining('距离下次重置剩余'), findsNothing);
    expect(find.textContaining('套餐到期'), findsNothing);
    expect(find.text('香港 01 · IPLC'), findsWidgets);
    expect(find.text('1 个节点'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DedicatedDashboardView)),
    );
    expect(
      container.read(groupsProvider).single.all.map((proxy) => proxy.name),
      containsAll(<String>['剩余流量：100 GB', '距离下次重置剩余：12 天', '套餐到期：2027-01-01']),
      reason: 'info nodes are filtered only in the dedicated frontend',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker speed tests visible nodes with stagger and refreshes', (
    tester,
  ) async {
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(
      tester,
      account,
      profile: _profile.copyWith(selectedMap: const {'节点选择': '香港 01 · IPLC'}),
      extraOverrides: [
        proxiesActionProvider.overrideWith(_RecordingProxiesAction.new),
        currentProfileIdProvider.overrideWithBuild((_, _) => _profile.id),
      ],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DedicatedDashboardView)),
    );
    final action =
        container.read(proxiesActionProvider.notifier)
            as _RecordingProxiesAction;

    await tester.tap(find.byKey(const ValueKey('node-floating-bar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('node-picker-test')));
    await tester.pumpAndSettle();

    expect(action.testedCalls, hasLength(1));
    final call = action.testedCalls.single;
    expect(call.group, '节点选择');
    expect(call.interval, const Duration(milliseconds: 100));
    expect(call.proxies.map((proxy) => proxy.name), [
      '故障转移',
      '自动选择',
      '香港 01 · IPLC',
      '香港 02 · BGP',
    ]);

    await tester.tap(find.byKey(const ValueKey('node-picker-refresh')));
    await tester.pumpAndSettle();
    expect(action.updates, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('node picker drops close and has equal large action buttons', (
    tester,
  ) async {
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(tester, account);

    await tester.tap(find.byKey(const ValueKey('node-floating-bar')));
    await tester.pumpAndSettle();

    expect(find.byTooltip('关闭'), findsNothing);
    expect(find.byTooltip('测速'), findsOneWidget);
    expect(find.byTooltip('更新节点'), findsOneWidget);
    final testSize = tester.getSize(
      find.byKey(const ValueKey('node-picker-test')),
    );
    final refreshSize = tester.getSize(
      find.byKey(const ValueKey('node-picker-refresh')),
    );
    expect(testSize, refreshSize);
    expect(testSize, const Size(42, 42));
    expect(tester.takeException(), isNull);
  });

  testWidgets('latency colors use 400ms and 900ms thresholds', (tester) async {
    final account = _Account([_sub(expiredAt: null)]);
    await _pump(tester, account);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DedicatedDashboardView)),
    );
    final url = container.read(patchClashConfigProvider).testUrl;

    Future<void> setDelay(int value) async {
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(Delay(name: '香港 01 · IPLC', url: url, value: value));
      await tester.pumpAndSettle();
    }

    Color? colorOf(String text) =>
        tester.widget<Text>(find.text(text)).style?.color;

    await setDelay(400);
    expect(colorOf('400 ms'), const Color(0xFF15803D));
    await setDelay(401);
    expect(colorOf('401 ms'), const Color(0xFFB45309));
    await setDelay(900);
    expect(colorOf('900 ms'), const Color(0xFFB45309));
    await setDelay(901);
    expect(colorOf('901 ms'), const Color(0xFFC2410C));
    await setDelay(-1);
    expect(colorOf('超时'), const Color(0xFFB42318));
    expect(tester.takeException(), isNull);
  });
}
