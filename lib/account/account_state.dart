import '../gvboard/gvboard.dart';
import '../oss/oss.dart';

enum AccountStatus {
  loading,
  unauthenticated,
  authenticating,
  online,
  offline,
  expired,
}

enum ReconnectTrigger { auto, manual }

enum ReconnectStage {
  refreshingOss,
  checkingSession,
  switchingApi,
  signingIn,
  loadingUser,
}

class ReconnectAttempt {
  const ReconnectAttempt({required this.trigger, required this.stage});

  final ReconnectTrigger trigger;
  final ReconnectStage stage;

  ReconnectAttempt withStage(ReconnectStage stage) =>
      ReconnectAttempt(trigger: trigger, stage: stage);
}

const _unset = Object();

class AccountState {
  const AccountState({
    required this.status,
    this.oss,
    this.user,
    this.error,
    this.remainingSeconds,
    this.syncing = false,
    this.reconnect,
    this.hasOssCache = false,
    this.lastOnlineAt,
  });

  final AccountStatus status;
  final OssConfig? oss;
  final GvboardUserInfo? user;
  final String? error;
  final int? remainingSeconds;

  /// Whether the cold-start background restore is still running while the
  /// cached offline content is shown. Confirmed offline is [isOffline] without
  /// this flag.
  final bool syncing;
  final ReconnectAttempt? reconnect;
  final bool hasOssCache;
  final int? lastOnlineAt;

  bool get isReady =>
      status == AccountStatus.online || status == AccountStatus.offline;
  bool get isOffline => status == AccountStatus.offline;

  AccountState copyWith({
    AccountStatus? status,
    Object? oss = _unset,
    Object? user = _unset,
    Object? error = _unset,
    Object? remainingSeconds = _unset,
    bool? syncing,
    Object? reconnect = _unset,
    bool? hasOssCache,
    Object? lastOnlineAt = _unset,
  }) {
    return AccountState(
      status: status ?? this.status,
      oss: identical(oss, _unset) ? this.oss : oss as OssConfig?,
      user: identical(user, _unset) ? this.user : user as GvboardUserInfo?,
      error: identical(error, _unset) ? this.error : error as String?,
      remainingSeconds: identical(remainingSeconds, _unset)
          ? this.remainingSeconds
          : remainingSeconds as int?,
      syncing: syncing ?? this.syncing,
      reconnect: identical(reconnect, _unset)
          ? this.reconnect
          : reconnect as ReconnectAttempt?,
      hasOssCache: hasOssCache ?? this.hasOssCache,
      lastOnlineAt: identical(lastOnlineAt, _unset)
          ? this.lastOnlineAt
          : lastOnlineAt as int?,
    );
  }
}

class AccountSnapshot {
  const AccountSnapshot({required this.api, required this.credentials});

  final GvboardApi api;
  final ({
    String email,
    String password,
    String? token,
    String? ossId,
    String? apiId,
    int? lastOnlineAt,
  })
  credentials;
}
