import 'package:gvboard/common/common.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:gvboard/models/models.dart';

List<Group> computeSort({
  required List<Group> groups,
  required ProxiesSortType sortType,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  List<Proxy> sortOfDelay({
    required List<Group> groups,
    required List<Proxy> proxies,
    required DelayMap delayMap,
    required Map<String, String> selectedMap,
    required String testUrl,
  }) {
    final delayStates = {
      for (final proxy in proxies)
        proxy.name: computeProxyDelayState(
          proxyName: proxy.name,
          testUrl: testUrl,
          groups: groups,
          selectedMap: selectedMap,
          delayMap: delayMap,
        ),
    };
    return List.of(proxies)
      ..sort((a, b) => delayStates[a.name]!.compareTo(delayStates[b.name]!));
  }

  List<Proxy> sortOfName(List<Proxy> proxies) {
    return List.of(proxies)..sort((a, b) => a.name.compareTo(b.name));
  }

  return groups.map((group) {
    final proxies = group.all;
    final newProxies = switch (sortType) {
      ProxiesSortType.none => proxies,
      ProxiesSortType.delay => sortOfDelay(
        groups: groups,
        proxies: proxies,
        delayMap: delayMap,
        selectedMap: selectedMap,
        testUrl: group.testUrl.takeFirstValid([defaultTestUrl]),
      ),
      ProxiesSortType.name => sortOfName(proxies),
    };
    return group.copyWith(all: newProxies);
  }).toList();
}

/// Built-in adapters whose delay probe always fails, so a timeout says nothing.
const _unprobeableProxyTypes = {
  'Reject',
  'RejectDrop',
  'Pass',
  'PassRule',
  'Rematch',
  'Compatible',
  'Dns',
};

List<Group> computeHideTimeout({
  required List<Group> groups,
  required List<Group> allGroups,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  final realStates = <String, SelectedProxyState>{};
  final proxyTypes = {
    for (final group in allGroups)
      for (final proxy in group.all) proxy.name: proxy.type,
  };
  return groups.map((group) {
    final groupTestUrl = group.testUrl.takeFirstValid([defaultTestUrl]);
    final groupWithNow = allGroups.getGroup(group.name) ?? group;
    final selectedName = groupWithNow.getCurrentSelectedName(
      selectedMap[group.name] ?? '',
    );
    final visible = group.all.where((proxy) {
      // A group's delay is its pick's, and hiding it would take away the only
      // way to choose the group where the mode does not show it on its own.
      if (proxy.name == selectedName ||
          allGroups.getGroup(proxy.name) != null) {
        return true;
      }
      final state = realStates.putIfAbsent(
        proxy.name,
        () => computeRealSelectedProxyState(
          proxy.name,
          groups: allGroups,
          selectedMap: selectedMap,
        ),
      );
      if (_unprobeableProxyTypes.contains(proxyTypes[state.proxyName])) {
        return true;
      }
      final testUrl = state.testUrl.takeFirstValid([groupTestUrl]);
      final delay = delayMap[testUrl]?[state.proxyName];
      return delay == null || delay > 0;
    }).toList();
    return group.copyWith(all: visible.isEmpty ? group.all : visible);
  }).toList();
}

SelectedProxyState getRealSelectedProxyState(
  SelectedProxyState state, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  if (state.proxyName.isEmpty) return state;
  final group = groups.getGroup(state.proxyName);
  final newState = state.copyWith(group: true);
  if (group == null) return newState;
  final currentSelectedName = group.getCurrentSelectedName(
    selectedMap[newState.proxyName] ?? '',
  );
  if (currentSelectedName.isEmpty) {
    return newState;
  }
  return getRealSelectedProxyState(
    newState.copyWith(proxyName: currentSelectedName, testUrl: group.testUrl),
    groups: groups,
    selectedMap: selectedMap,
  );
}

SelectedProxyState computeRealSelectedProxyState(
  String proxyName, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  return getRealSelectedProxyState(
    SelectedProxyState(proxyName: proxyName),
    groups: groups,
    selectedMap: selectedMap,
  );
}

String delayTestKey(String testUrl, String proxyName) {
  return '$testUrl\u0000$proxyName';
}

DelayState computeProxyDelayState({
  required String proxyName,
  required String testUrl,
  required List<Group> groups,
  required Map<String, String> selectedMap,
  required DelayMap delayMap,
}) {
  final state = computeRealSelectedProxyState(
    proxyName,
    groups: groups,
    selectedMap: selectedMap,
  );
  final currentDelayMap =
      delayMap[state.testUrl.takeFirstValid([testUrl])] ?? {};
  final delay = currentDelayMap[state.proxyName];
  return DelayState(delay: delay ?? 0, group: state.group);
}

/// Node types whose transport is TCP-based and can be measured by dialing the
/// configured server port directly. Unknown or UDP-based types fall back to the
/// regular URL test, so newly added mihomo protocols keep working without a
/// core change.
const _directTcpDelayProxyTypes = {
  'ss',
  'shadowsocks',
  'ssr',
  'shadowsocksr',
  'vmess',
  'vless',
  'trojan',
  'socks',
  'socks5',
  'http',
  'snell',
  'ssh',
  'anytls',
};

bool usesDirectTcpDelay(String proxyType) =>
    _directTcpDelayProxyTypes.contains(proxyType.trim().toLowerCase());

const _udpDelayDisplayFactor = 0.7;

/// UDP-based nodes always go through the URL test; their successful result is
/// shown 30% lower so it is comparable with the direct TCP handshake tests.
int? udpAdjustedDelay(int? value) {
  if (value == null || value <= 0) return value;
  final adjusted = (value * _udpDelayDisplayFactor).round();
  return adjusted < 1 ? 1 : adjusted;
}

/// Subscription information nodes meant for the open-source client. The
/// dedicated client already shows the same details on its dashboard.
const _dedicatedInfoProxyKeywords = ['剩余流量', '距离下次重置剩余', '套餐到期'];

bool isDedicatedInfoProxy(String name) {
  final trimmed = name.trim();
  return _dedicatedInfoProxyKeywords.any(trimmed.contains);
}

/// Built-in outbounds the UI never offers while global mode is selected.
/// They stay in the core config; this only filters the frontend.
const hiddenGlobalProxyNames = {'DIRECT', 'REJECT', 'Gvboard'};

bool isProfileAutoUpdateDue(Profile profile, {DateTime? now}) {
  if (!profile.autoUpdate || profile.type != ProfileType.url) {
    return false;
  }
  final last = profile.lastUpdateDate;
  if (last == null) return true;
  return !last.add(profile.autoUpdateDuration).isAfter(now ?? DateTime.now());
}

bool needsSubscriptionProfileDownload(
  Profile? existing, {
  required String url,
  DateTime? now,
}) {
  if (existing == null ||
      existing.url != url ||
      existing.type != ProfileType.url) {
    return true;
  }
  return isProfileAutoUpdateDue(existing.copyWith(autoUpdate: true), now: now);
}

/// The group the dedicated dashboard's floating node bar and lightning test
/// target: the first visible group, or the first real group when none is
/// marked visible.
Group? mainDedicatedGroup({
  required List<Group> visibleGroups,
  required List<Group> allGroups,
}) {
  final visibleNames = {for (final group in visibleGroups) group.name};
  for (final group in allGroups) {
    if (visibleNames.contains(group.name)) return group;
  }
  for (final group in allGroups) {
    if (group.name != GroupName.GLOBAL.name) return group;
  }
  return null;
}

/// Members the dedicated node picker shows, in the same order: hidden
/// subscription info nodes and, in global mode, built-in outbounds are removed;
/// fallback/auto groups stay at the top.
List<Proxy> dedicatedSelectableProxies(
  Group group, {
  required bool globalMode,
}) {
  final members = group.all
      .where(
        (proxy) =>
            !isDedicatedInfoProxy(proxy.name) &&
            !(globalMode && hiddenGlobalProxyNames.contains(proxy.name)),
      )
      .toList();
  int rank(Proxy proxy) => switch (proxy.name) {
    '故障转移' => 0,
    '自动选择' => 1,
    _ => 2,
  };
  final indexed = members.indexed.toList()
    ..sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
  return [for (final item in indexed) item.$2];
}
