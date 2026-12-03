import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import '../models/auth_models.dart';
import '../models/realtime_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/api_client.dart';
import '../services/avatar_repository.dart';
import '../services/backup_platform.dart';
import '../services/e2ee_service.dart';
import '../services/local_backup_service.dart';
import '../services/message_service.dart';
import '../services/music_service.dart';
import '../services/push_notification_service.dart';
import '../services/realtime_service.dart';
import '../services/secure_storage_service.dart';

enum AppStatus { booting, signedOut, signedIn, failed }

final class AppController extends ChangeNotifier {
  AppController({PushNotificationService? pushService}) {
    storage = SecureStorageService();
    realtime = RealtimeService();
    push = pushService ?? PushNotificationService();
    api = ApiClient(
      storage: storage,
      onSessionChanged: _handleSessionChanged,
    );
    avatars = AvatarRepository(api: api);
    messages = MessageService(
      api: api,
      storage: storage,
      e2ee: E2eeService(),
    );
    ai = AiAssistantService(
      api: api,
      storage: storage,
      messages: messages,
      realtime: realtime,
    );
    backup = LocalBackupService(
      storage: storage,
      api: api,
      realtime: realtime,
      messages: messages,
    );
    storage.onAccountDataChanged = (_) => backup.markDirty();
    _realtimeSubscription = realtime.events.listen(_handleRealtimeEvent);
    _pushSubscription = push.events.listen(_handlePushEvent);
  }

  late final SecureStorageService storage;
  late final RealtimeService realtime;
  late final PushNotificationService push;
  late final ApiClient api;
  late final AvatarRepository avatars;
  late final MessageService messages;
  late final AiAssistantService ai;

  /// Encrypted local history and `.mychat` backups.
  late final LocalBackupService backup;

  /// App-wide music player; libmpv starts only on the first playback.
  final MusicService music = MusicService();
  late final StreamSubscription<RealtimeEvent> _realtimeSubscription;
  late final StreamSubscription<PushEvent> _pushSubscription;

  AppStatus _status = AppStatus.booting;
  bool _busy = false;
  String? _error;
  String? _realtimeError;
  String? _foregroundPushNotice;
  String? _pendingPushConversationId;
  String? _recoveryAttemptedForToken;
  String? _activePushSessionKey;
  int _totalUnreadCount = 0;
  int _domainRevision = 0;
  bool _disposed = false;
  String? _backupNotice;

  /// One-time message about a restore (shown as a banner after login).
  String? get backupNotice => _backupNotice;

  void clearBackupNotice() {
    _backupNotice = null;
    _notify();
  }

  AppStatus get status => _status;
  bool get busy => _busy;
  String? get error => _error;
  String? get realtimeError => _realtimeError;
  String? get foregroundPushNotice => _foregroundPushNotice;
  int get totalUnreadCount => _totalUnreadCount;
  int get domainRevision => _domainRevision;
  bool get pushConfigured => AppConfig.firebaseConfigured;
  bool get pushAvailable => push.enabled;
  bool get pushInitialized => push.initialized;
  SessionData? get session => api.session;

  Future<void> bootstrap() async {
    _status = AppStatus.booting;
    _error = null;
    _notify();
    try {
      final SessionData? restored = await storage.restoreSession();
      api.useSession(restored);
      if (restored == null) {
        _status = AppStatus.signedOut;
        _notify();
        return;
      }
      final UserProfile current = await api.getMe();
      await api.adoptCurrentUser(current);
      _status = AppStatus.signedIn;
      await _refreshUnreadBestEffort();
    } on ApiException catch (exception) {
      if (exception.statusCode == 401) {
        await api.clearLocalSession();
        _status = AppStatus.signedOut;
        _error = '登录已过期，请重新登录';
      } else {
        _status = AppStatus.failed;
        _error = exception.toString();
      }
    } on Object catch (exception) {
      _status = AppStatus.failed;
      _error = '无法恢复本地会话：$exception';
    }
    _notify();
  }

  /// Whether this install already holds [username]'s device keys. Without
  /// them, a login creates a new device that cannot read older messages, so
  /// the login screen offers to restore a backup first.
  Future<bool> hasDeviceKeys(String username) async {
    try {
      return await storage.readIdentity(username) != null;
    } on Object {
      return false;
    }
  }

  /// Logs in. With [restoreFrom], the backup is restored first (unlocked
  /// with the same [password]), so the login reuses the backup's device.
  Future<void> login({
    required String username,
    required String password,
    required String deviceName,
    BackupFile? restoreFrom,
  }) async {
    await _runAuth(() async {
      RestoreResult? restored;
      if (restoreFrom != null) {
        restored = await backup.restore(
          restoreFrom,
          username: username,
          password: password,
          signedIn: false,
        );
      }
      DeviceIdentity identity = await storage.getOrCreateIdentity(username);
      try {
        await api.login(
          username: username,
          password: password,
          deviceName: deviceName,
          platform: AppConfig.devicePlatform,
          identity: identity,
        );
      } on ApiException catch (error) {
        if (restored == null ||
            !restored.identityRestored ||
            error.statusCode != 401 ||
            !error.message.contains('revoked')) {
          rethrow;
        }
        // The backup's device was revoked meanwhile: keep the restored
        // history and settings, continue as a new device.
        await storage.deleteIdentity(username);
        identity = await storage.getOrCreateIdentity(username);
        await api.login(
          username: username,
          password: password,
          deviceName: deviceName,
          platform: AppConfig.devicePlatform,
          identity: identity,
        );
        _backupNotice = '备份中的设备已被撤销，已作为新设备登录。'
            '已恢复${restored.summary.describe()}。';
        restored = null;
      }
      await _afterPasswordAuth(password);
      if (restored != null) {
        _backupNotice = '已从备份恢复${restored.summary.describe()}'
            '（备份时间 ${_localTime(restored.header.createdAt)}）。';
      }
    });
  }

  Future<void> register({
    required String username,
    required String displayName,
    required String password,
    required String deviceName,
  }) async {
    await _runAuth(() async {
      final DeviceIdentity identity =
          await storage.getOrCreateIdentity(username);
      await api.register(
        username: username,
        displayName: displayName,
        password: password,
        deviceName: deviceName,
        platform: AppConfig.devicePlatform,
        identity: identity,
      );
      await _afterPasswordAuth(password);
    });
  }

  /// The server just accepted [password]: make sure backups can be written
  /// and start a first sync + backup in the background.
  Future<void> _afterPasswordAuth(String password) async {
    final SessionData? current = api.session;
    if (current == null) {
      return;
    }
    try {
      await backup.attach(current);
      await backup.ensureEnabled(password);
      unawaited(backup.backupNow().then((_) {}, onError: (Object _) {}));
    } on Object {
      // Backups must never block signing in; the profile page shows status.
    }
  }

  /// Restores [file] into the signed-in account. When the backup holds a
  /// different device key, switches this install back to that device so
  /// the server's history decrypts again, and revokes the device it
  /// replaces. Returns a summary for the user.
  Future<String> restoreBackup(BackupFile file, String password) async {
    final SessionData? current = api.session;
    if (current == null) {
      throw StateError('尚未登录');
    }
    final RestoreResult result = await backup.restore(
      file,
      username: current.username,
      password: password,
      signedIn: true,
    );
    String note = '已恢复${result.summary.describe()}。';
    final DeviceIdentity? previous = result.backupIdentity;
    if (result.identityDiffers && previous != null) {
      final DeviceIdentity? replaced = await storage.readIdentity(current.username);
      final String replacedDeviceId = current.device.id;
      await storage.writeIdentity(previous);
      try {
        await api.login(
          username: current.username,
          password: password,
          deviceName: current.device.name,
          platform: AppConfig.devicePlatform,
          identity: previous,
        );
        messages.clearCache();
        try {
          await api.revokeDevice(replacedDeviceId);
        } on Object {
          // The unused device can be revoked from the device list.
        }
        note += '已切换回备份中的设备密钥，之前的加密消息可以重新查看。';
      } on Object {
        if (replaced != null) {
          await storage.writeIdentity(replaced);
        }
        note += '备份中的设备密钥已不可用（可能已被撤销），本机继续使用当前设备。';
      }
    }
    ai.detach();
    unawaited(ai.ensureLoaded());
    notifyDomainChanged();
    return note;
  }

  static String _localTime(DateTime value) {
    final DateTime local = value.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> uploadAvatar(Uint8List bytes) async {
    final String? userId = session?.user.id;
    if (userId == null) {
      throw StateError('尚未登录');
    }
    await api.uploadAvatar(bytes);
    avatars.invalidate(userId);
    notifyDomainChanged();
  }

  Future<void> deleteAvatar() async {
    final String? userId = session?.user.id;
    if (userId == null) {
      throw StateError('尚未登录');
    }
    await api.deleteAvatar();
    avatars.invalidate(userId);
    notifyDomainChanged();
  }

  void notifyDomainChanged() {
    _domainRevision += 1;
    _notify();
  }

  String? consumePendingPushConversationId() {
    final String? value = _pendingPushConversationId;
    _pendingPushConversationId = null;
    return value;
  }

  void clearForegroundPushNotice() {
    _foregroundPushNotice = null;
    _notify();
  }

  Future<void> logout() async {
    if (_busy) {
      return;
    }
    _busy = true;
    _error = null;
    _notify();
    // Captures the account first, so the last backup finishes after the
    // session is cleared.
    unawaited(backup.detach());
    try {
      await push.stopForSession();
      await api.logout();
    } on Object {
      // Local logout remains available if push or the server is unreachable.
    } finally {
      realtime.stop();
      await api.clearLocalSession();
      avatars.clear();
      messages.clearCache();
      ai.detach();
      unawaited(music.clear());
      _activePushSessionKey = null;
      _pendingPushConversationId = null;
      _foregroundPushNotice = null;
      _totalUnreadCount = 0;
      _status = AppStatus.signedOut;
      _busy = false;
      _notify();
    }
  }

  void clearRealtimeError() {
    _realtimeError = null;
    _notify();
  }

  Future<void> _runAuth(Future<void> Function() operation) async {
    if (_busy) {
      return;
    }
    _busy = true;
    _error = null;
    _notify();
    try {
      await operation();
      _status = AppStatus.signedIn;
      await _refreshUnreadBestEffort();
    } on Object catch (exception) {
      _error = exception.toString();
      _status = AppStatus.signedOut;
    } finally {
      _busy = false;
      _notify();
    }
  }

  void _handleSessionChanged(SessionData? next) {
    _recoveryAttemptedForToken = null;
    if (next == null) {
      realtime.stop();
      unawaited(backup.detach());
      _activePushSessionKey = null;
      if (_status != AppStatus.booting) {
        _status = AppStatus.signedOut;
      }
    } else {
      realtime.connect(next.accessToken);
      unawaited(backup.attach(next));
      unawaited(ai.ensureLoaded());
      final String pushKey = '${next.username}:${next.device.id}';
      if (_activePushSessionKey != pushKey) {
        _activePushSessionKey = pushKey;
        unawaited(push.startForSession(api));
      }
    }
    _notify();
  }

  void _handleRealtimeEvent(RealtimeEvent event) {
    if (event is RealtimeConnected) {
      if (_realtimeError != null) {
        _realtimeError = null;
        _notify();
      }
      // Messages may have arrived while offline; refresh badges.
      unawaited(_refreshUnreadAndNotify());
    } else if (event is RealtimeProblem) {
      _realtimeError = event.statusCode == null
          ? event.message
          : '${event.message}（${event.statusCode}）';
      if (event.statusCode == 401) {
        unawaited(_recoverRealtime());
      }
      _notify();
    } else if (event is RealtimeDisconnected) {
      final String? token = api.session?.accessToken;
      if (token != null && _recoveryAttemptedForToken != token) {
        _recoveryAttemptedForToken = token;
        unawaited(_recoverRealtime());
      }
    } else if (event is UnreadNotification) {
      _totalUnreadCount = event.totalUnreadCount;
      _notify();
    }
  }

  void _handlePushEvent(PushEvent event) {
    if (event.openedFromNotification) {
      _pendingPushConversationId = event.conversationId;
    } else {
      _foregroundPushNotice = '收到一条新消息';
    }
    _notify();
  }

  Future<void> _refreshUnreadBestEffort() async {
    if (api.session == null) {
      return;
    }
    try {
      _totalUnreadCount = (await api.getUnreadSummary()).totalUnreadCount;
    } on Object {
      // Unread badges must not block authentication or message access.
    }
  }

  Future<void> _refreshUnreadAndNotify() async {
    await _refreshUnreadBestEffort();
    _notify();
  }

  Future<void> _recoverRealtime() async {
    if (api.session == null) {
      return;
    }
    try {
      await api.getMe();
      realtime.connect(api.session!.accessToken);
    } on Object catch (exception) {
      _realtimeError = exception.toString();
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_realtimeSubscription.cancel());
    unawaited(_pushSubscription.cancel());
    unawaited(realtime.dispose());
    unawaited(push.dispose());
    ai.dispose();
    backup.dispose();
    music.dispose();
    api.dispose();
    super.dispose();
  }
}
