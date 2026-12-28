import 'package:flutter/foundation.dart';

enum AuthActivityPhase { oss, site, login, register, reset, emailCode }

enum AuthActivityType {
  ossLocalReading,
  ossLocalFound,
  ossLocalMissing,
  ossRemoteAttempt,
  ossRemoteFailureRetryNext,
  ossRemoteSuccess,
  ossRemoteFailed,
  ossSearchingLocal,
  ossCheckingBundled,
  ossBundledFound,
  ossBundledMissing,
  ossCheckingCache,
  ossCacheFound,
  ossCacheMissing,
  ossRefreshFailed,
  siteAttempt,
  siteFailureRetryNext,
  siteFailureRetrySame,
  siteFailureTerminal,
  siteWebsiteAttempt,
  siteWebsiteSuccess,
  siteWebsiteMissing,
  siteWebsiteInvalid,
  siteSuccess,
  siteSuccessNoSuffix,
  siteFailed,
  authAttempt,
  authFailureRetryNext,
  authFailureRetrySame,
  authFailureTerminal,
  authVerifying,
  authLoadingUser,
  authSaving,
  authSuccess,
  authFailed,
}

enum AuthFailureKind {
  timeout,
  connection,
  tls,
  http,
  server,
  decrypt,
  format,
  unknown,
}

class AuthFailureInfo {
  const AuthFailureInfo({
    required this.kind,
    this.statusCode,
    this.detail = '',
  });

  final AuthFailureKind kind;
  final int? statusCode;
  final String detail;
}

class AuthActivity {
  const AuthActivity({
    required this.phase,
    required this.type,
    this.attempt,
    this.total,
    this.retry,
    this.retryTotal,
    this.endpoint,
    this.apiId,
    this.count,
    this.failure,
  });

  final AuthActivityPhase phase;
  final AuthActivityType type;
  final int? attempt;
  final int? total;
  final int? retry;
  final int? retryTotal;
  final String? endpoint;
  final String? apiId;
  final int? count;
  final AuthFailureInfo? failure;

  bool get isFailure =>
      type == AuthActivityType.ossRemoteFailed ||
      type == AuthActivityType.ossRefreshFailed ||
      type == AuthActivityType.siteFailureTerminal ||
      type == AuthActivityType.siteFailed ||
      type == AuthActivityType.siteWebsiteMissing ||
      type == AuthActivityType.siteWebsiteInvalid ||
      type == AuthActivityType.authFailureTerminal ||
      type == AuthActivityType.authFailed;
}

class AuthActivityEntry {
  const AuthActivityEntry({
    required this.id,
    required this.timestamp,
    required this.activity,
  });

  final int id;
  final DateTime timestamp;
  final AuthActivity activity;
}

typedef AuthActivityCallback = void Function(AuthActivity activity);

class AuthActivityLog extends ChangeNotifier {
  AuthActivityLog({this.maxEntries = 80});

  final int maxEntries;
  final List<AuthActivityEntry> _entries = [];
  int _nextId = 0;

  List<AuthActivityEntry> get entries => List.unmodifiable(_entries);

  AuthActivity? get latest => _entries.isEmpty ? null : _entries.last.activity;

  void add(AuthActivity activity) {
    _entries.add(
      AuthActivityEntry(
        id: _nextId++,
        timestamp: DateTime.now(),
        activity: activity,
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    notifyListeners();
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }
}
