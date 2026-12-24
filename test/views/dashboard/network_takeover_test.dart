import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/views/dashboard/widgets/network_takeover.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    globalState.container = container;
    container.read(viewSizeProvider.notifier).value = const Size(400, 800);
  });

  tearDown(() => container.dispose());

  Future<void> pumpCard(WidgetTester tester, Widget card) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          child: Scaffold(body: ListView(children: [card])),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool systemProxy() => container.read(networkSettingProvider).systemProxy;
  bool tun() => container.read(patchClashConfigProvider).tun.enable;

  testWidgets('Chinese locales label the switch 代理模式', (tester) async {
    for (final locale in const [
      Locale('zh'),
      Locale('zh', 'CN'),
      Locale('zh', 'TW'),
    ]) {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            locale: locale,
            child: const Scaffold(body: ProxyModeCard()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('代理模式'), findsOneWidget);
      expect(find.text('系统代理'), findsOneWidget);
      expect(find.text('虚拟网卡'), findsOneWidget);
      expect(find.text('Proxy mode'), findsNothing);
    }
  });

  testWidgets('system proxy and virtual NIC are mutually exclusive', (
    tester,
  ) async {
    await pumpCard(tester, const ProxyModeCard());

    expect(systemProxy(), isTrue);
    expect(tun(), isFalse);

    await tester.tap(find.text('TUN').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isFalse);
    expect(tun(), isTrue);

    await tester.tap(find.text('TUN').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isFalse);
    expect(tun(), isTrue);

    await tester.tap(find.text('System proxy').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isTrue);
    expect(tun(), isFalse);
  });

  testWidgets('choosing a mode repairs a state with both on or both off', (
    tester,
  ) async {
    container
        .read(networkSettingProvider.notifier)
        .update((state) => state.copyWith(systemProxy: false));
    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith.tun(enable: false));
    await pumpCard(tester, const ProxyModeCard());

    await tester.tap(find.text('System proxy').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isTrue);
    expect(tun(), isFalse);

    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith.tun(enable: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('System proxy').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isTrue);
    expect(tun(), isFalse);

    await tester.tap(find.text('TUN').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isFalse);
    expect(tun(), isTrue);
  });

  testWidgets('the proxy mode info explains both modes', (tester) async {
    await pumpCard(tester, const ProxyModeCard());

    await tester.tap(find.byTooltip('代理模式说明'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.textContaining(
        '系统代理\n'
        '让支持代理的软件自动使用代理\n'
        '大多数浏览器和app都支持使用此模式\n'
        '如果某些app无法使用，请切换虚拟网卡',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        '虚拟网卡\n'
        '全面接管设备的网络流量，尽可能让更多软件都能使用代理',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('我知道了'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('the VPN switch flips its setting both ways', (tester) async {
    await pumpCard(tester, const VpnCard());
    final switchFinder = find.byType(DashboardSwitch);

    expect(container.read(vpnSettingProvider).enable, isTrue);
    expect(tester.widget<DashboardSwitch>(switchFinder).value, isTrue);

    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(container.read(vpnSettingProvider).enable, isFalse);
    expect(tester.widget<DashboardSwitch>(switchFinder).value, isFalse);

    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(container.read(vpnSettingProvider).enable, isTrue);
  });

  testWidgets('tapping the VPN row flips it in place', (tester) async {
    await pumpCard(tester, const VpnCard());

    await tester.tap(find.text('VPN').last);
    await tester.pumpAndSettle();

    expect(find.byType(CommonScaffold), findsNothing);
    expect(container.read(vpnSettingProvider).enable, isFalse);
  });

  testWidgets('the desktop proxy bar switches modes in its control row', (
    tester,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600,
                height: 64,
                child: DashboardDensityScope(
                  density: DashboardDensity.standard,
                  scale: 1,
                  child: ProxyModeBar(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('TUN').last);
    await tester.pumpAndSettle();
    expect(systemProxy(), isFalse);
    expect(tun(), isTrue);
    expect(tester.takeException(), isNull);
  });
}
