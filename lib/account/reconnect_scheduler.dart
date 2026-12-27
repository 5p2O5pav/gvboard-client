import 'dart:async';

import 'account_controller.dart';
import 'account_state.dart';

typedef ReconnectTimerFactory =
    Timer Function(Duration duration, void Function() callback);

/// Drives automatic reconnect attempts while the account is confirmed offline.
///
/// Attempts use bounded backoff while the app is in the foreground. A network
/// change, returning to the foreground or a manual retry resets the backoff and
/// attempts immediately. The timer is cancelled whenever the state leaves
/// confirmed offline or the app goes to the background.
class ReconnectScheduler {
  ReconnectScheduler({
    required AccountController account,
    List<Duration>? backoff,
    bool foreground = true,
    ReconnectTimerFactory? timerFactory,
  }) : _account = account,
       _backoff = backoff ?? defaultBackoff,
       _foreground = foreground,
       _timerFactory = timerFactory ?? Timer.new {
    assert(_backoff.isNotEmpty);
  }

  static const defaultBackoff = <Duration>[
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
  ];

  final AccountController _account;
  final List<Duration> _backoff;
  final ReconnectTimerFactory _timerFactory;

  Timer? _timer;
  int _nextIndex = 0;
  bool _foreground;
  bool _started = false;
  bool _disposed = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    _account.addListener(_handleAccountChanged);
    _handleAccountChanged();
  }

  bool get _eligible {
    if (!_foreground) return false;
    final state = _account.state;
    return state.isOffline &&
        !state.syncing &&
        state.reconnect == null &&
        !_disposed;
  }

  void _handleAccountChanged() {
    if (_disposed) return;
    final state = _account.state;
    if (!state.isOffline) {
      _cancelTimer();
      _nextIndex = 0;
      return;
    }
    final reconnect = state.reconnect;
    if (reconnect != null) {
      _cancelTimer();
      if (reconnect.trigger == ReconnectTrigger.manual) {
        _nextIndex = 0;
      }
      return;
    }
    if (state.syncing || !_foreground) {
      _cancelTimer();
      return;
    }
    _schedule();
  }

  void _schedule() {
    if (_timer != null || !_eligible) return;
    final delay = _backoff[_nextIndex.clamp(0, _backoff.length - 1)];
    _timer = _timerFactory(delay, _onTimer);
  }

  void _onTimer() {
    _cancelTimer();
    if (_disposed || !_eligible) return;
    _nextIndex = (_nextIndex + 1).clamp(0, _backoff.length - 1);
    unawaited(_attempt(ReconnectTrigger.auto));
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  /// Called when the device reports a usable network. Resets backoff and tries
  /// reconnecting immediately if the account is confirmed offline.
  void notifyNetworkAvailable() {
    if (_disposed || !_eligible) return;
    _cancelTimer();
    _nextIndex = 0;
    unawaited(_attempt(ReconnectTrigger.auto));
  }

  /// The app move between foreground and background pauses or resumes the
  /// automatic retry loop. Returning to the foreground retries immediately.
  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    if (!foreground) {
      _cancelTimer();
      return;
    }
    if (!_eligible) return;
    _cancelTimer();
    _nextIndex = 0;
    unawaited(_attempt(ReconnectTrigger.auto));
  }

  Future<void> _attempt(ReconnectTrigger trigger) async {
    try {
      if (_disposed || !_eligible) return;
      await _account.reconnect(trigger: trigger);
    } on Object {
      // AccountController turns network failures into offline state updates;
      // the listener above schedules the next attempt.
    } finally {
      if (!_disposed && _eligible) {
        _schedule();
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelTimer();
    if (_started) {
      _account.removeListener(_handleAccountChanged);
    }
  }
}
