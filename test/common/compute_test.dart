import 'package:gvboard/common/compute.dart';
import 'package:gvboard/enum/enum.dart';
import 'package:gvboard/models/models.dart';
import 'package:test/test.dart';

void main() {
  group('computeRealSelectedProxyState', () {
    test('returns state unchanged when proxyName is empty', () {
      final state = computeRealSelectedProxyState(
        '',
        groups: [],
        selectedMap: {},
      );
      expect(state.proxyName, '');
      expect(state.group, false);
    });

    test('resolves to leaf proxy not in any group', () {
      final state = computeRealSelectedProxyState(
        'proxy-a',
        groups: [],
        selectedMap: {},
      );
      expect(state.proxyName, 'proxy-a');
      expect(state.group, true);
    });

    test('resolves single-hop chain via selectedMap', () {
      final groups = [
        const Group(
          name: 'auto',
          type: GroupType.URLTest,
          all: [
            Proxy(name: 'proxy-a', type: 'ss'),
            Proxy(name: 'proxy-b', type: 'ss'),
          ],
        ),
      ];
      final selectedMap = {'auto': 'proxy-a'};
      final state = computeRealSelectedProxyState(
        'auto',
        groups: groups,
        selectedMap: selectedMap,
      );
      expect(state.proxyName, 'proxy-a');
      expect(state.group, true);
      expect(state.testUrl, isNull);
    });

    test('resolves multi-hop chain', () {
      final groups = [
        const Group(
          name: 'group-a',
          type: GroupType.Selector,
          testUrl: 'http://test-a.com',
          all: [
            Proxy(name: 'group-b', type: 'ss'),
            Proxy(name: 'proxy-x', type: 'ss'),
          ],
        ),
        const Group(
          name: 'group-b',
          type: GroupType.URLTest,
          testUrl: 'http://test-b.com',
          all: [Proxy(name: 'proxy-leaf', type: 'ss')],
        ),
      ];
      final selectedMap = {'group-a': 'group-b', 'group-b': 'proxy-leaf'};
      final state = computeRealSelectedProxyState(
        'group-a',
        groups: groups,
        selectedMap: selectedMap,
      );
      expect(state.proxyName, 'proxy-leaf');
      expect(state.group, true);
      expect(state.testUrl, 'http://test-b.com');
    });

    test('stops at group when selectedMap has no entry', () {
      final groups = [
        const Group(
          name: 'group-a',
          type: GroupType.Selector,
          all: [Proxy(name: 'proxy-a', type: 'ss')],
        ),
      ];
      final state = computeRealSelectedProxyState(
        'group-a',
        groups: groups,
        selectedMap: {},
      );
      expect(state.proxyName, 'group-a');
      expect(state.group, true);
    });

    test('URLTest group prefers realNow over selectedMap value', () {
      final groups = [
        const Group(
          name: 'auto',
          type: GroupType.URLTest,
          now: 'proxy-fast',
          all: [
            Proxy(name: 'proxy-fast', type: 'ss'),
            Proxy(name: 'proxy-slow', type: 'ss'),
          ],
        ),
      ];
      final state = computeRealSelectedProxyState(
        'auto',
        groups: groups,
        selectedMap: {'auto': 'proxy-slow'},
      );
      expect(state.proxyName, 'proxy-fast');
    });

    test('Selector group prefers selectedMap value over realNow', () {
      final groups = [
        const Group(
          name: 'selector',
          type: GroupType.Selector,
          now: 'proxy-a',
          all: [
            Proxy(name: 'proxy-a', type: 'ss'),
            Proxy(name: 'proxy-b', type: 'ss'),
          ],
        ),
      ];
      final state = computeRealSelectedProxyState(
        'selector',
        groups: groups,
        selectedMap: {'selector': 'proxy-b'},
      );
      expect(state.proxyName, 'proxy-b');
    });
  });

  group('computeProxyDelayState', () {
    test('returns delay from delayMap for resolved proxy', () {
      final groups = [
        const Group(
          name: 'auto',
          type: GroupType.URLTest,
          all: [Proxy(name: 'proxy-a', type: 'ss')],
        ),
      ];
      final delayMap = <String, Map<String, int?>>{
        'http://test.com': {'proxy-a': 120},
      };
      final state = computeProxyDelayState(
        proxyName: 'auto',
        testUrl: 'http://test.com',
        groups: groups,
        selectedMap: {'auto': 'proxy-a'},
        delayMap: delayMap,
      );
      expect(state.delay, 120);
      expect(state.group, true);
    });

    test('returns delay 0 when proxy not found in delayMap', () {
      final state = computeProxyDelayState(
        proxyName: 'proxy-x',
        testUrl: 'http://test.com',
        groups: [],
        selectedMap: {},
        delayMap: {},
      );
      expect(state.delay, 0);
    });

    test('uses group testUrl over default when available', () {
      final groups = [
        const Group(
          name: 'auto',
          type: GroupType.URLTest,
          testUrl: 'http://group-test.com',
          all: [Proxy(name: 'proxy-a', type: 'ss')],
        ),
      ];
      final delayMap = <String, Map<String, int?>>{
        'http://group-test.com': {'proxy-a': 50},
      };
      final state = computeProxyDelayState(
        proxyName: 'auto',
        testUrl: 'http://default.com',
        groups: groups,
        selectedMap: {'auto': 'proxy-a'},
        delayMap: delayMap,
      );
      expect(state.delay, 50);
    });

    test('falls back to default testUrl when group has no testUrl', () {
      final groups = [
        const Group(
          name: 'auto',
          type: GroupType.URLTest,
          all: [Proxy(name: 'proxy-a', type: 'ss')],
        ),
      ];
      final delayMap = <String, Map<String, int?>>{
        'http://default.com': {'proxy-a': 80},
      };
      final state = computeProxyDelayState(
        proxyName: 'auto',
        testUrl: 'http://default.com',
        groups: groups,
        selectedMap: {'auto': 'proxy-a'},
        delayMap: delayMap,
      );
      expect(state.delay, 80);
    });
  });

  group('computeSort', () {
    late List<Group> groups;
    late DelayMap delayMap;

    setUp(() {
      groups = [
        const Group(
          name: 'proxies',
          type: GroupType.Selector,
          all: [
            Proxy(name: 'proxy-c', type: 'ss'),
            Proxy(name: 'proxy-a', type: 'ss'),
            Proxy(name: 'proxy-b', type: 'ss'),
          ],
        ),
      ];
      delayMap = <String, Map<String, int?>>{
        'http://test.com': {'proxy-a': 100, 'proxy-b': 50, 'proxy-c': 0},
      };
    });

    test('ProxiesSortType.none preserves original order', () {
      final result = computeSort(
        groups: groups,
        sortType: ProxiesSortType.none,
        delayMap: delayMap,
        selectedMap: {},
        defaultTestUrl: 'http://test.com',
      );
      expect(result[0].all.map((p) => p.name).toList(), [
        'proxy-c',
        'proxy-a',
        'proxy-b',
      ]);
    });

    test('ProxiesSortType.name sorts alphabetically', () {
      final result = computeSort(
        groups: groups,
        sortType: ProxiesSortType.name,
        delayMap: delayMap,
        selectedMap: {},
        defaultTestUrl: 'http://test.com',
      );
      expect(result[0].all.map((p) => p.name).toList(), [
        'proxy-a',
        'proxy-b',
        'proxy-c',
      ]);
    });

    test('ProxiesSortType.delay sorts by delay value', () {
      final result = computeSort(
        groups: groups,
        sortType: ProxiesSortType.delay,
        delayMap: delayMap,
        selectedMap: {},
        defaultTestUrl: 'http://test.com',
      );
      final names = result[0].all.map((p) => p.name).toList();
      expect(names.indexOf('proxy-b'), lessThan(names.indexOf('proxy-a')));
    });

    test('preserves group count in result', () {
      final multiGroups = [
        ...groups,
        const Group(
          name: 'other',
          type: GroupType.Selector,
          all: [Proxy(name: 'p1', type: 'ss')],
        ),
      ];
      final result = computeSort(
        groups: multiGroups,
        sortType: ProxiesSortType.none,
        delayMap: {},
        selectedMap: {},
        defaultTestUrl: '',
      );
      expect(result.length, 2);
    });
  });

  group('Group.getCurrentSelectedName', () {
    test('URLTest group returns realNow when non-empty', () {
      const group = Group(
        name: 'auto',
        type: GroupType.URLTest,
        now: 'proxy-fast',
      );
      expect(group.getCurrentSelectedName('proxy-input'), 'proxy-fast');
    });

    test('URLTest group falls back to proxyName when now is null', () {
      const group = Group(name: 'auto', type: GroupType.URLTest);
      expect(group.getCurrentSelectedName('proxy-input'), 'proxy-input');
    });

    test('URLTest group returns empty when both now and proxyName empty', () {
      const group = Group(name: 'auto', type: GroupType.URLTest);
      expect(group.getCurrentSelectedName(''), '');
    });

    test('Selector group returns proxyName when non-empty', () {
      const group = Group(
        name: 'sel',
        type: GroupType.Selector,
        now: 'proxy-now',
      );
      expect(group.getCurrentSelectedName('proxy-selected'), 'proxy-selected');
    });

    test('Selector group falls back to realNow when proxyName empty', () {
      const group = Group(
        name: 'sel',
        type: GroupType.Selector,
        now: 'proxy-now',
      );
      expect(group.getCurrentSelectedName(''), 'proxy-now');
    });

    test('Selector group falls back to realNow when the pick left it', () {
      const group = Group(
        name: 'sel',
        type: GroupType.Selector,
        now: 'proxy-renamed',
        all: [Proxy(name: 'proxy-renamed', type: 'ss')],
      );
      expect(group.getCurrentSelectedName('proxy-old'), 'proxy-renamed');
    });

    test('Selector group returns empty when both empty', () {
      const group = Group(name: 'sel', type: GroupType.Selector);
      expect(group.getCurrentSelectedName(''), '');
    });
  });

  group('computeHideTimeout', () {
    const defaultTestUrl = 'https://default.test';

    List<Group> hide({
      required List<Group> groups,
      required DelayMap delayMap,
      Map<String, String> selectedMap = const {},
    }) {
      return computeHideTimeout(
        groups: groups,
        allGroups: groups,
        delayMap: delayMap,
        selectedMap: selectedMap,
        defaultTestUrl: defaultTestUrl,
      );
    }

    const group = Group(
      name: 'sel',
      type: GroupType.Selector,
      all: [
        Proxy(name: 'fast', type: 'ss'),
        Proxy(name: 'slow', type: 'ss'),
        Proxy(name: 'untested', type: 'ss'),
      ],
    );

    test('drops the proxies whose last probe timed out', () {
      final groups = hide(
        groups: [group],
        delayMap: {
          defaultTestUrl: {'fast': 120, 'slow': -1},
        },
      );
      expect(groups.single.all.map((proxy) => proxy.name), [
        'fast',
        'untested',
      ]);
    });

    test('keeps a timed-out proxy while it is the selected one', () {
      final groups = hide(
        groups: [group],
        delayMap: {
          defaultTestUrl: {'slow': -1},
        },
        selectedMap: {'sel': 'slow'},
      );
      expect(groups.single.all.map((proxy) => proxy.name), [
        'fast',
        'slow',
        'untested',
      ]);
    });

    test('keeps built-in adapters a delay probe cannot reach', () {
      const withBuiltins = Group(
        name: 'sel',
        type: GroupType.Selector,
        all: [
          Proxy(name: 'slow', type: 'ss'),
          Proxy(name: 'REJECT', type: 'Reject'),
          Proxy(name: 'PASS', type: 'Pass'),
          Proxy(name: 'blocked', type: 'Selector'),
        ],
      );
      const blocked = Group(
        name: 'blocked',
        type: GroupType.Selector,
        all: [Proxy(name: 'REJECT', type: 'Reject')],
      );
      final groups = hide(
        groups: [withBuiltins, blocked],
        delayMap: {
          defaultTestUrl: {'slow': -1, 'REJECT': -1, 'PASS': -1},
        },
      );
      expect(groups.first.all.map((proxy) => proxy.name), [
        'REJECT',
        'PASS',
        'blocked',
      ]);
    });

    test("reads a group's own test url", () {
      const withTestUrl = Group(
        name: 'sel',
        type: GroupType.Selector,
        testUrl: 'https://group.test',
        all: [
          Proxy(name: 'fast', type: 'ss'),
          Proxy(name: 'slow', type: 'ss'),
        ],
      );
      expect(
        hide(
          groups: [withTestUrl],
          delayMap: {
            defaultTestUrl: {'slow': -1},
          },
        ).single.all,
        hasLength(2),
      );
      expect(
        hide(
          groups: [withTestUrl],
          delayMap: {
            'https://group.test': {'slow': -1},
          },
        ).single.all.map((proxy) => proxy.name),
        ['fast'],
      );
    });
  });

  group('delay display policy', () {
    test('classifies direct TCP and UDP fallback node types', () {
      expect(usesDirectTcpDelay('ss'), isTrue);
      expect(usesDirectTcpDelay('Shadowsocks'), isTrue);
      expect(usesDirectTcpDelay('Trojan'), isTrue);
      expect(usesDirectTcpDelay('hysteria2'), isFalse);
      expect(usesDirectTcpDelay('TUIC'), isFalse);
      expect(usesDirectTcpDelay('future-udp-protocol'), isFalse);
    });

    test('discounts successful UDP URL delays by 30 percent', () {
      expect(udpAdjustedDelay(200), 140);
      expect(udpAdjustedDelay(1), 1);
      expect(udpAdjustedDelay(0), 0);
      expect(udpAdjustedDelay(-1), -1);
      expect(udpAdjustedDelay(-2), -2);
      expect(udpAdjustedDelay(null), isNull);
    });

    test('recognises subscription info node names', () {
      expect(isDedicatedInfoProxy('剩余流量：100 GB'), isTrue);
      expect(isDedicatedInfoProxy('距离下次重置剩余：12 天'), isTrue);
      expect(isDedicatedInfoProxy('套餐到期：2027-01-01'), isTrue);
      expect(isDedicatedInfoProxy('香港 01 · IPLC'), isFalse);
    });
  });

  group('automatic profile update due', () {
    Profile profile({
      DateTime? lastUpdateDate,
      Duration interval = const Duration(days: 1),
      bool autoUpdate = true,
      ProfileType type = ProfileType.url,
    }) => Profile(
      id: 1,
      type: type,
      autoUpdate: autoUpdate,
      autoUpdateDuration: interval,
      lastUpdateDate: lastUpdateDate,
    );

    final now = DateTime(2026, 1, 2, 12);
    test('missing last update is due immediately', () {
      expect(isProfileAutoUpdateDue(profile(), now: now), isTrue);
    });
    test('a fresh profile is skipped until its interval passes', () {
      expect(
        isProfileAutoUpdateDue(
          profile(lastUpdateDate: now.subtract(const Duration(hours: 23))),
          now: now,
        ),
        isFalse,
      );
      expect(
        isProfileAutoUpdateDue(
          profile(lastUpdateDate: now.subtract(const Duration(hours: 24))),
          now: now,
        ),
        isTrue,
      );
      expect(
        isProfileAutoUpdateDue(
          profile(lastUpdateDate: now.subtract(const Duration(hours: 25))),
          now: now,
        ),
        isTrue,
      );
    });
    test('disabled, non-url and zero intervals are handled', () {
      expect(
        isProfileAutoUpdateDue(
          profile(
            lastUpdateDate: now.subtract(const Duration(days: 2)),
            autoUpdate: false,
          ),
          now: now,
        ),
        isFalse,
      );
      expect(
        isProfileAutoUpdateDue(
          profile(
            lastUpdateDate: now.subtract(const Duration(days: 2)),
            type: ProfileType.file,
          ),
          now: now,
        ),
        isFalse,
      );
      expect(
        isProfileAutoUpdateDue(
          profile(
            lastUpdateDate: now.subtract(const Duration(seconds: 1)),
            interval: Duration.zero,
          ),
          now: now,
        ),
        isTrue,
      );
    });

    test('subscription sync downloads only when missing, changed, or due', () {
      final fresh = profile(
        lastUpdateDate: now.subtract(const Duration(hours: 1)),
      );
      expect(
        needsSubscriptionProfileDownload(null, url: 'https://a', now: now),
        isTrue,
      );
      expect(
        needsSubscriptionProfileDownload(
          fresh.copyWith(url: 'https://old'),
          url: 'https://new',
          now: now,
        ),
        isTrue,
      );
      expect(
        needsSubscriptionProfileDownload(
          fresh.copyWith(url: 'https://same'),
          url: 'https://same',
          now: now,
        ),
        isFalse,
      );
      expect(
        needsSubscriptionProfileDownload(
          fresh.copyWith(
            url: 'https://same',
            lastUpdateDate: now.subtract(const Duration(hours: 24)),
          ),
          url: 'https://same',
          now: now,
        ),
        isTrue,
      );
    });
  });

  group('dedicated startup group helpers', () {
    test('prefers a visible group and falls back past GLOBAL', () {
      const global = Group(
        type: GroupType.Selector,
        name: 'GLOBAL',
        all: [Proxy(name: 'hk', type: 'ss')],
      );
      const nodeGroup = Group(
        type: GroupType.Selector,
        name: '节点选择',
        all: [Proxy(name: 'hk', type: 'ss')],
      );
      expect(
        mainDedicatedGroup(
          visibleGroups: const [nodeGroup],
          allGroups: const [global, nodeGroup],
        ),
        nodeGroup,
      );
      expect(
        mainDedicatedGroup(
          visibleGroups: const [],
          allGroups: const [global, nodeGroup],
        ),
        nodeGroup,
      );
      expect(
        mainDedicatedGroup(visibleGroups: const [], allGroups: const [global]),
        isNull,
      );
    });

    test('filters info and global builtins and pins specials first', () {
      const group = Group(
        type: GroupType.Selector,
        name: 'GLOBAL',
        all: [
          Proxy(name: '剩余流量：1GB', type: 'Vmess'),
          Proxy(name: '香港 01', type: 'Shadowsocks'),
          Proxy(name: 'DIRECT', type: 'Direct'),
          Proxy(name: '自动选择', type: 'URLTest'),
          Proxy(name: 'REJECT', type: 'Reject'),
          Proxy(name: '故障转移', type: 'Fallback'),
          Proxy(name: '套餐到期：2027-01-01', type: 'Vmess'),
          Proxy(name: '日本 01', type: 'Shadowsocks'),
        ],
      );
      expect(
        dedicatedSelectableProxies(
          group,
          globalMode: true,
        ).map((proxy) => proxy.name),
        ['故障转移', '自动选择', '香港 01', '日本 01'],
      );
      expect(
        dedicatedSelectableProxies(
          group,
          globalMode: false,
        ).map((proxy) => proxy.name),
        ['故障转移', '自动选择', '香港 01', 'DIRECT', 'REJECT', '日本 01'],
      );
    });
  });
}
