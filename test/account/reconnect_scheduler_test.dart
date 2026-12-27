import 'dart:async';

import 'package:gvboard/account/account.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _active = false;
  }
}

class _TestAccount extends AccountController {
  _TestAccount(AccountState initial) {
    value = initial;
  }

  final calls = <ReconnectTrigger>[];
  Completer<bool>? gate;

  @override
  Future<bool> reconnect({
    ReconnectTrigger trigger = ReconnectTrigger.manual,
  }) async {
    calls.add(trigger);
    final pending = gate;
    if (pending != null) return pending.future;
    return false;
  }
}

const _offline = AccountState(status: AccountStatus.offline);
const _syncing = AccountState(status: AccountStatus.offline, syncing: true);
const _online = AccountState(status: AccountStatus.online);

void main() {
  late _TestAccount account;
  late List<_FakeTimer> timers;

  Timer timerFactory(Duration duration, void Function() callback) {
    final timer = _FakeTimer(duration, callback);
    timers.add(timer);
    return timer;
  }

  ReconnectScheduler buildScheduler({
    List<Duration> backoff = const [
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ],
    bool foreground = true,
  }) {
    final result = ReconnectScheduler(
      account: account,
      backoff: backoff,
      foreground: foreground,
      timerFactory: timerFactory,
    );
    addTearDown(result.dispose);
    return result..start();
  }

  setUp(() {
    account = _TestAccount(_offline);
    addTearDown(account.dispose);
    timers = [];
  });

  Future<void> flush() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  test('waits for confirmed offline and uses capped backoff', () async {
    account.value = _syncing;
    buildScheduler();
    expect(timers, isEmpty);

    account.value = _offline;
    expect(timers, hasLength(1));
    expect(timers.single.duration, const Duration(seconds: 5));

    timers.single.callback();
    await flush();
    expect(account.calls, [ReconnectTrigger.auto]);
    expect(timers, hasLength(2));
    expect(timers.last.duration, const Duration(seconds: 15));

    timers.last.callback();
    await flush();
    expect(account.calls, [ReconnectTrigger.auto, ReconnectTrigger.auto]);
    expect(timers, hasLength(3));
    expect(timers.last.duration, const Duration(seconds: 30));

    timers.last.callback();
    await flush();
    expect(timers, hasLength(4));
    expect(timers.last.duration, const Duration(seconds: 30));
  });

  test('stops scheduling once the account is online', () async {
    buildScheduler();
    expect(timers, hasLength(1));

    account.value = _online;
    expect(timers.single.isActive, isFalse);
    final count = timers.length;
    await flush();
    expect(timers, hasLength(count));
  });

  test(
    'network availability resets backoff and attempts immediately',
    () async {
      final scheduler = buildScheduler();
      timers.single.callback();
      await flush();
      expect(timers.last.duration, const Duration(seconds: 15));

      scheduler.notifyNetworkAvailable();
      await flush();
      expect(account.calls, [ReconnectTrigger.auto, ReconnectTrigger.auto]);
      expect(timers.last.duration, const Duration(seconds: 5));
    },
  );

  test('manual retry cancels the timer and resets backoff', () async {
    final scheduler = buildScheduler();
    timers.single.callback();
    await flush();
    expect(timers.last.duration, const Duration(seconds: 15));

    account.value = _offline.copyWith(
      reconnect: const ReconnectAttempt(
        trigger: ReconnectTrigger.manual,
        stage: ReconnectStage.checkingSession,
      ),
    );
    expect(timers.last.isActive, isFalse);

    account.value = _offline.copyWith(error: 'failed');
    expect(timers.last.duration, const Duration(seconds: 5));

    scheduler.dispose();
    expect(timers.last.isActive, isFalse);
  });

  test(
    'background pauses retries and foreground retries immediately',
    () async {
      final scheduler = buildScheduler();
      expect(timers.single.isActive, isTrue);

      scheduler.setForeground(false);
      expect(timers.single.isActive, isFalse);
      scheduler.notifyNetworkAvailable();
      await flush();
      expect(account.calls, isEmpty);

      scheduler.setForeground(true);
      await flush();
      expect(account.calls, [ReconnectTrigger.auto]);
      expect(timers.last.duration, const Duration(seconds: 5));
    },
  );

  test('background never schedules even on state changes', () async {
    account.value = _offline;
    buildScheduler(foreground: false);
    expect(timers, isEmpty);

    account.value = _online;
    account.value = _offline;
    expect(timers, isEmpty);
  });

  test('does not schedule while a reconnect is in flight', () async {
    final gate = Completer<bool>();
    account.gate = gate;
    buildScheduler();
    timers.single.callback();
    await flush();
    expect(account.calls, [ReconnectTrigger.auto]);
    expect(timers.where((timer) => timer.isActive), isEmpty);

    gate.complete(false);
    await flush();
    expect(timers.last.duration, const Duration(seconds: 15));
  });
}
