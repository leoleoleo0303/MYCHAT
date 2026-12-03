import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/ai_models.dart';
import '../models/auth_models.dart';
import '../models/conversation_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/realtime_models.dart';
import 'api_client.dart';
import 'backup_archive.dart';
import 'backup_platform.dart';
import 'media_blob_store.dart';
import 'message_archive.dart';
import 'message_service.dart';
import 'realtime_service.dart';
import 'secure_storage_service.dart';
import 'vault_crypto.dart';
import 'vault_files.dart';

/// The backup belongs to another account, or cannot be used here.
final class BackupMismatchException implements Exception {
  const BackupMismatchException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What a backup holds (or what a restore brought back).
final class BackupSummary {
  const BackupSummary({
    this.conversations = 0,
    this.messages = 0,
    this.settings = 0,
    this.mediaItems = 0,
    this.files = 0,
  });

  factory BackupSummary.fromJson(JsonMap json) => BackupSummary(
        conversations: optionalInt(json, 'conversations') ?? 0,
        messages: optionalInt(json, 'messages') ?? 0,
        settings: optionalInt(json, 'settings') ?? 0,
        mediaItems: optionalInt(json, 'mediaItems') ?? 0,
        files: optionalInt(json, 'files') ?? 0,
      );

  final int conversations;
  final int messages;
  final int settings;
  final int mediaItems;
  final int files;

  JsonMap toJson() => <String, dynamic>{
        'conversations': conversations,
        'messages': messages,
        'settings': settings,
        'mediaItems': mediaItems,
        'files': files,
      };

  String describe() => <String>[
        '$conversations 个会话',
        '$messages 条消息',
        '$settings 项设置',
        if (mediaItems > 0) '$mediaItems 个素材',
        if (files > 0) '$files 个附件',
      ].join('、');
}

final class RestoreResult {
  const RestoreResult({
    required this.header,
    required this.summary,
    required this.backupIdentity,
    required this.identityRestored,
    required this.identityDiffers,
  });

  final BackupHeader header;
  final BackupSummary summary;

  /// Device keys stored in the backup, if any.
  final DeviceIdentity? backupIdentity;

  /// The backup's device keys were installed (fresh install).
  final bool identityRestored;

  /// This install already has different device keys; switching to the
  /// backup's keys makes the server-side history readable again.
  final bool identityDiffers;
}

/// Password-wrapped copy of the account's local key.
final class _Wrap {
  const _Wrap({
    required this.userId,
    required this.kdf,
    required this.wrappedKey,
  });

  factory _Wrap.fromJson(JsonMap json) => _Wrap(
        userId: requireString(json, 'userId'),
        kdf: KdfParams.fromJson(requireJsonMap(json['kdf'], 'kdf')),
        wrappedKey: base64Decode(requireString(json, 'wrappedKey')),
      );

  final String userId;
  final KdfParams kdf;
  final Uint8List wrappedKey;

  JsonMap toJson() => <String, dynamic>{
        'userId': userId,
        'kdf': kdf.toJson(),
        'wrappedKey': base64Encode(wrappedKey),
      };
}

final class _Prefs {
  const _Prefs({
    this.auto = true,
    this.lastBackupAt,
    this.lastLocation,
    this.lastSummary,
  });

  factory _Prefs.fromJson(JsonMap json) {
    final Object? summary = json['lastSummary'];
    return _Prefs(
      auto: json['auto'] != false,
      lastBackupAt: optionalDateTime(json, 'lastBackupAt'),
      lastLocation: optionalString(json, 'lastLocation'),
      lastSummary: summary is Map<String, dynamic>
          ? BackupSummary.fromJson(summary)
          : null,
    );
  }

  final bool auto;
  final DateTime? lastBackupAt;
  final String? lastLocation;
  final BackupSummary? lastSummary;

  _Prefs copyWith({
    bool? auto,
    DateTime? lastBackupAt,
    String? lastLocation,
    BackupSummary? lastSummary,
  }) =>
      _Prefs(
        auto: auto ?? this.auto,
        lastBackupAt: lastBackupAt ?? this.lastBackupAt,
        lastLocation: lastLocation ?? this.lastLocation,
        lastSummary: lastSummary ?? this.lastSummary,
      );

  JsonMap toJson() => <String, dynamic>{
        'auto': auto,
        if (lastBackupAt != null)
          'lastBackupAt': lastBackupAt!.toUtc().toIso8601String(),
        if (lastLocation != null) 'lastLocation': lastLocation,
        if (lastSummary != null) 'lastSummary': lastSummary!.toJson(),
      };
}

/// Everything about the signed-in account that a backup needs. Captured so
/// a backup started at logout can finish after the session is gone.
final class _Account {
  _Account({
    required this.username,
    required this.userId,
    required this.displayName,
    required this.key,
    required this.archive,
    required this.wrap,
    required this.prefs,
  });

  final String username;
  final String userId;
  String displayName;
  final Uint8List key;
  final MessageArchive archive;
  _Wrap? wrap;
  _Prefs prefs;
  bool dirty = false;
}

/// Encrypted local storage and backups.
///
/// * Chat history this device decrypts is kept in an encrypted local vault
///   (see [MessageArchive]).
/// * A backup file (`.mychat`) holds the device keys, settings, AI data and
///   the vault. It is written automatically to a folder that survives
///   uninstalling the app (see [BackupPlatform]) and unlocks with the login
///   password. Restoring it on a fresh install brings back the same device
///   keys, so the server's encrypted history becomes readable again.
final class LocalBackupService extends ChangeNotifier {
  LocalBackupService({
    required SecureStorageService storage,
    required ApiClient api,
    required RealtimeService realtime,
    required MessageService messages,
    BackupPlatform? platform,
    VaultFiles Function(String username)? openFiles,
    this.autoDelay = const Duration(minutes: 2),
  })  : _storage = storage,
        _api = api,
        _messages = messages,
        _platform = platform ?? createBackupPlatform(),
        _openFiles = openFiles ?? openVaultFiles {
    _subscription = realtime.events.listen(_handleRealtime);
  }

  final SecureStorageService _storage;
  final ApiClient _api;
  final MessageService _messages;
  final BackupPlatform _platform;
  final VaultFiles Function(String username) _openFiles;
  final Duration autoDelay;
  late final StreamSubscription<RealtimeEvent> _subscription;

  _Account? _account;
  Future<void>? _attaching;
  String? _attachingFor;
  Timer? _autoTimer;
  Future<void> _queue = Future<void>.value();
  bool _busy = false;
  String? _progress;
  String? _lastError;
  bool _disposed = false;

  BackupPlatform get platform => _platform;
  bool get attached => _account != null;

  /// Backups can be written (the password-wrapped key exists).
  bool get enabled => _account?.wrap != null;
  bool get autoSupported => _platform.supportsAutoBackup;
  bool get autoBackup => autoSupported && (_account?.prefs.auto ?? false);
  DateTime? get lastBackupAt => _account?.prefs.lastBackupAt;
  String? get lastLocation => _account?.prefs.lastLocation;
  BackupSummary? get lastSummary => _account?.prefs.lastSummary;
  bool get busy => _busy;
  String? get progress => _progress;
  String? get lastError => _lastError;
  String get automaticFolder => _platform.autoBackupFolder;
  String? get vaultLocation => _account?.archive.files.location;
  bool get vaultPersistent => _account?.archive.files.persistent ?? false;

  // --------------------------------------------------------------- session

  Future<void> attach(SessionData session) {
    final String username = session.username;
    final _Account? current = _account;
    if (current != null && current.username == username) {
      current.displayName = session.user.displayName;
      return Future<void>.value();
    }
    if (_attachingFor == username && _attaching != null) {
      return _attaching!;
    }
    _closeCurrent();
    _attachingFor = username;
    return _attaching = _open(session).whenComplete(() {
      if (_attachingFor == username) {
        _attachingFor = null;
      }
    });
  }

  Future<void> _open(SessionData session) async {
    final String username = session.username;
    Uint8List? key = await _readKey(username);
    if (key == null) {
      key = VaultCrypto.newKey();
      await _storage.writeVaultValue(username, 'key', base64Encode(key));
    }
    _Wrap? wrap;
    try {
      final String? raw = await _storage.readVaultValue(username, 'wrap');
      if (raw != null) {
        final _Wrap value = _Wrap.fromJson(requireJsonMap(jsonDecode(raw)));
        // A wrap made for a deleted account with the same name is useless.
        wrap = value.userId == session.user.id ? value : null;
      }
    } on Object {
      wrap = null;
    }
    _Prefs prefs = const _Prefs();
    try {
      final String? raw = await _storage.readVaultValue(username, 'prefs');
      if (raw != null) {
        prefs = _Prefs.fromJson(requireJsonMap(jsonDecode(raw)));
      }
    } on Object {
      prefs = const _Prefs();
    }
    if (_attachingFor != username || _disposed) {
      return;
    }
    final MessageArchive archive = MessageArchive(
      files: _openFiles(username),
      key: key,
      onChanged: markDirty,
    );
    _account = _Account(
      username: username,
      userId: session.user.id,
      displayName: session.user.displayName,
      key: key,
      archive: archive,
      wrap: wrap,
      prefs: prefs,
    );
    _messages.archive = archive;
    _notify();
  }

  /// Flushes local data and, if anything changed, writes a last automatic
  /// backup. Safe to leave unawaited: it captured what it needs.
  Future<void> detach() async {
    final _Account? account = _account;
    _closeCurrent();
    if (account == null) {
      return;
    }
    try {
      await account.archive.flush();
    } on Object {
      // Nothing else to do on the way out.
    }
    if (account.dirty && account.wrap != null && account.prefs.auto && autoSupported) {
      try {
        await _exclusive(() => _writeAutomatic(account));
      } on Object {
        // Best effort on the way out; the vault itself is already flushed.
      }
    }
    account.archive.dispose();
  }

  void _closeCurrent() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _attachingFor = null;
    _attaching = null;
    if (_account != null) {
      _account = null;
      _messages.archive = null;
      _progress = null;
      _lastError = null;
      _notify();
    }
  }

  Future<Uint8List?> _readKey(String username) async {
    final String? raw = await _storage.readVaultValue(username, 'key');
    if (raw == null) {
      return null;
    }
    final Uint8List key = base64Decode(raw);
    return key.length == VaultCrypto.keyLength ? key : null;
  }

  Future<_Account> _requireAccount() async {
    await _attaching;
    final _Account? account = _account;
    if (account == null) {
      throw StateError('尚未登录');
    }
    return account;
  }

  // ------------------------------------------------------------ password

  /// Wraps the local key with [password] if no wrap exists yet. Call right
  /// after the server accepted [password] (login or register).
  Future<void> ensureEnabled(String password) async {
    final _Account account = await _requireAccount();
    if (account.wrap == null) {
      await _createWrap(account, password);
      _notify();
    }
  }

  /// Turns on backups for a session restored without a password prompt.
  /// Returns false when [password] is wrong.
  Future<bool> enableWithPassword(String password) async {
    final _Account account = await _requireAccount();
    if (!await _api.verifyPassword(password)) {
      return false;
    }
    await _createWrap(account, password);
    _notify();
    unawaited(backupNow().then((_) {}, onError: (Object _) {}));
    return true;
  }

  Future<void> _createWrap(_Account account, String password) async {
    final KdfParams kdf = KdfParams(salt: VaultCrypto.randomBytes(16));
    final Uint8List kek = await VaultCrypto.deriveKek(password, kdf);
    final Uint8List wrapped = await VaultCrypto.seal(
      kek,
      account.key,
      BackupHeader.wrapAssociatedData(
        username: account.username,
        userId: account.userId,
        kdf: kdf,
      ),
    );
    final _Wrap wrap = _Wrap(userId: account.userId, kdf: kdf, wrappedKey: wrapped);
    await _storage.writeVaultValue(account.username, 'wrap', jsonEncode(wrap.toJson()));
    account.wrap = wrap;
    account.dirty = true;
  }

  Future<void> setAutoBackup(bool value) async {
    final _Account account = await _requireAccount();
    account.prefs = account.prefs.copyWith(auto: value);
    await _savePrefs(account);
    if (!value) {
      _autoTimer?.cancel();
    }
    _notify();
  }

  Future<void> _savePrefs(_Account account) => _storage.writeVaultValue(
        account.username,
        'prefs',
        jsonEncode(account.prefs.toJson()),
      );

  // -------------------------------------------------------- auto backups

  /// Something worth backing up changed.
  void markDirty() {
    final _Account? account = _account;
    if (account == null) {
      return;
    }
    account.dirty = true;
    if (account.wrap != null && account.prefs.auto && autoSupported) {
      _autoTimer?.cancel();
      _autoTimer = Timer(autoDelay, () => unawaited(_autoBackup(account)));
    }
  }

  /// The app went to the background: write pending changes now, while the
  /// OS still lets the process run.
  void onAppPaused() {
    final _Account? account = _account;
    if (account != null && account.dirty) {
      _autoTimer?.cancel();
      unawaited(_autoBackup(account));
    }
  }

  Future<void> _autoBackup(_Account account) async {
    if (!identical(_account, account) ||
        account.wrap == null ||
        !account.prefs.auto ||
        !autoSupported) {
      return;
    }
    try {
      await _exclusive(() => _writeAutomatic(account));
    } on Object catch (error) {
      _lastError = '自动备份失败：$error';
      _notify();
    }
  }

  Future<BackupSummary> _writeAutomatic(_Account account) async {
    account.dirty = false;
    final BackupBuffer buffer = await _platform.createBuffer();
    final BackupSummary summary;
    try {
      summary = await _build(account, buffer, full: false);
    } on Object {
      account.dirty = true;
      await buffer.discard();
      rethrow;
    }
    try {
      final String location =
          await _platform.publish(buffer, automaticBackupName(account.username));
      account.prefs = account.prefs.copyWith(
        lastBackupAt: DateTime.now().toUtc(),
        lastLocation: location,
        lastSummary: summary,
      );
      await _savePrefs(account);
      if (identical(_account, account)) {
        _lastError = null;
      }
    } on Object {
      account.dirty = true;
      rethrow;
    }
    _notify();
    return summary;
  }

  /// Syncs the full history into the vault, then writes the automatic
  /// backup (or, on the web, downloads it).
  Future<BackupSummary> backupNow({bool syncHistory = true}) async {
    final _Account account = await _requireAccount();
    if (account.wrap == null) {
      throw StateError('请先输入登录密码开启本地加密备份');
    }
    return _exclusive(() async {
      _setBusy(true);
      try {
        if (syncHistory) {
          await _syncHistory(account);
        }
        if (autoSupported) {
          return await _writeAutomatic(account);
        }
        _progress = '正在生成备份文件…';
        _notify();
        final BackupBuffer buffer = await _platform.createBuffer();
        final BackupSummary summary = await _build(account, buffer, full: false);
        await _platform.export(buffer, automaticBackupName(account.username));
        account.prefs = account.prefs.copyWith(
          lastBackupAt: DateTime.now().toUtc(),
          lastLocation: _platform.autoBackupFolder,
          lastSummary: summary,
        );
        await _savePrefs(account);
        return summary;
      } on Object catch (error) {
        _lastError = '备份失败：$error';
        rethrow;
      } finally {
        _setBusy(false);
      }
    });
  }

  /// Backup including cached attachments, saved where the user chooses
  /// (Download/MYChat on Android). Returns the location, or null if cancelled.
  Future<String?> exportFull() async {
    final _Account account = await _requireAccount();
    if (account.wrap == null) {
      throw StateError('请先输入登录密码开启本地加密备份');
    }
    return _exclusive(() async {
      _setBusy(true);
      try {
        await _syncHistory(account);
        _progress = '正在生成完整备份…';
        _notify();
        final BackupBuffer buffer = await _platform.createBuffer();
        try {
          await _build(account, buffer, full: true);
        } on Object {
          await buffer.discard();
          rethrow;
        }
        return await _platform.export(
          buffer,
          fullBackupName(account.username, DateTime.now()),
        );
      } on Object catch (error) {
        _lastError = '导出失败：$error';
        rethrow;
      } finally {
        _setBusy(false);
      }
    });
  }

  // --------------------------------------------------------------- build

  static const String _keysPath = 'keys/device.json';
  static const String _aiSettingsPath = 'settings/ai.json';
  static const String _aiConversationsPath = 'settings/ai-conversations.json';
  static const String _otherSettingsPath = 'settings/other.json';
  static const String _intentsPath = 'ai/intents.json';
  static const String _aiChatPath = 'ai/chat.jsonl';
  static const String _mediaIndexPath = 'ai/media-index.json';
  static const String _conversationsPath = 'conversations.json';

  static String _mediaPath(MediaLibraryItem item) {
    final String file = MessageArchive.filePath(item.id, item.name);
    return 'ai/media/${file.substring('files/'.length)}';
  }

  Future<BackupSummary> _build(
    _Account account,
    BackupBuffer sink, {
    required bool full,
  }) async {
    final _Wrap wrap = account.wrap!;
    final BackupWriter writer = await BackupWriter.start(
      sink,
      BackupHeader(
        archiveId: const Uuid().v4(),
        createdAt: DateTime.now().toUtc(),
        username: account.username,
        userId: account.userId,
        displayName: account.displayName,
        kind: full ? 'full' : 'auto',
        kdf: wrap.kdf,
        wrappedKey: wrap.wrappedKey,
      ),
      account.key,
    );

    final DeviceIdentity? identity = await _storage.readIdentity(account.username);
    if (identity != null) {
      await writer.addJson(_keysPath, <String, dynamic>{
        'username': account.username,
        ...SecureStorageService.identityToJson(identity),
      });
    }

    final Map<String, String> values =
        await _storage.readAllAccountValues(account.username);
    await _writeAccountValues(writer, values);

    int mediaItems = 0;
    final String? mediaIndex = values['ai.media'];
    if (mediaIndex != null) {
      try {
        final MediaBlobStore blobs = createMediaBlobStore(account.username);
        for (final MediaLibraryItem item in parseObjectList<MediaLibraryItem>(
          jsonDecode(mediaIndex),
          MediaLibraryItem.fromJson,
        )) {
          final Uint8List? bytes = await blobs.read(item.id);
          if (bytes != null) {
            await writer.add(_mediaPath(item), bytes);
            mediaItems += 1;
          }
        }
      } on FormatException {
        // A damaged index still leaves the raw value in settings.
      }
    }

    try {
      final Uint8List? conversations =
          await account.archive.readSealed(_conversationsPath);
      if (conversations != null) {
        await writer.add(_conversationsPath, conversations);
      }
    } on VaultAuthException {
      // Rewritten by the next sync.
    }

    int messages = 0;
    final Set<String> conversationIds = <String>{};
    await for (final ({String path, Uint8List bytes}) month
        in account.archive.exportMonths()) {
      await writer.add(month.path, month.bytes);
      conversationIds.add(month.path.split('/')[1]);
      messages += month.bytes.where((int byte) => byte == 0x0A).length;
    }

    int files = 0;
    if (full) {
      for (final VaultFileInfo info in await account.archive.files.list('files/')) {
        try {
          final Uint8List? bytes = await account.archive.readSealed(info.path);
          if (bytes != null) {
            await writer.add(info.path, bytes);
            files += 1;
          }
        } on VaultAuthException {
          // Skip a cache file sealed with an old key.
        }
      }
    }

    final BackupSummary summary = BackupSummary(
      conversations: conversationIds.length,
      messages: messages,
      settings: values.length,
      mediaItems: mediaItems,
      files: files,
    );
    await writer.finish(summary: summary.toJson());
    return summary;
  }

  /// Account values grouped into typed files: JSON objects for settings,
  /// JSON Lines for the AI chat log, anything unrecognised kept verbatim.
  static Future<void> _writeAccountValues(
    BackupWriter writer,
    Map<String, String> values,
  ) async {
    final JsonMap conversations = <String, dynamic>{};
    final JsonMap intents = <String, dynamic>{};
    final JsonMap other = <String, dynamic>{};
    final List<String> names = values.keys.toList()..sort();
    for (final String name in names) {
      final String raw = values[name]!;
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        other[name] = raw;
        continue;
      }
      if (name == 'ai.settings' && decoded is Map) {
        await writer.add(_aiSettingsPath, utf8.encode(raw));
      } else if (name.startsWith('ai.conv.')) {
        conversations[name.substring('ai.conv.'.length)] = decoded;
      } else if (name.startsWith('ai.intents.')) {
        intents[name.substring('ai.intents.'.length)] = decoded;
      } else if (name == 'ai.chat' && decoded is List) {
        await writer.add(
          _aiChatPath,
          utf8.encode(decoded.map((Object? turn) => '${jsonEncode(turn)}\n').join()),
        );
      } else if (name == 'ai.media' && decoded is List) {
        await writer.add(_mediaIndexPath, utf8.encode(raw));
      } else {
        other[name] = raw;
      }
    }
    if (conversations.isNotEmpty) {
      await writer.addJson(_aiConversationsPath, conversations);
    }
    if (intents.isNotEmpty) {
      await writer.addJson(_intentsPath, intents);
    }
    if (other.isNotEmpty) {
      await writer.addJson(_otherSettingsPath, other);
    }
  }

  /// Inverse of [_writeAccountValues].
  @visibleForTesting
  static Map<String, String> accountValuesFrom(Map<String, Uint8List> entries) {
    final Map<String, String> values = <String, String>{};
    String text(String path) => utf8.decode(entries[path]!);
    if (entries.containsKey(_aiSettingsPath)) {
      values['ai.settings'] = text(_aiSettingsPath);
    }
    if (entries.containsKey(_mediaIndexPath)) {
      values['ai.media'] = text(_mediaIndexPath);
    }
    if (entries.containsKey(_aiChatPath)) {
      values['ai.chat'] = jsonEncode(<Object?>[
        for (final String line in const LineSplitter().convert(text(_aiChatPath)))
          if (line.trim().isNotEmpty) jsonDecode(line),
      ]);
    }
    for (final (String path, String prefix) in <(String, String)>[
      (_aiConversationsPath, 'ai.conv.'),
      (_intentsPath, 'ai.intents.'),
    ]) {
      if (entries.containsKey(path)) {
        final JsonMap map = requireJsonMap(jsonDecode(text(path)), path);
        for (final MapEntry<String, dynamic> entry in map.entries) {
          values['$prefix${entry.key}'] = jsonEncode(entry.value);
        }
      }
    }
    if (entries.containsKey(_otherSettingsPath)) {
      final JsonMap map =
          requireJsonMap(jsonDecode(text(_otherSettingsPath)), _otherSettingsPath);
      for (final MapEntry<String, dynamic> entry in map.entries) {
        if (entry.value is String) {
          values[entry.key] = entry.value as String;
        }
      }
    }
    return values;
  }

  // -------------------------------------------------------------- restore

  Future<BackupFile?> findAutomatic(String username) => _platform.findAutomatic(
        automaticBackupName(SecureStorageService.normalizeUsername(username)),
      );

  Future<BackupFile?> pickFile() => _platform.pick();

  /// Reads only the plain header (no password needed).
  Future<BackupHeader> inspect(BackupFile file) async {
    final BackupReader reader = await BackupReader.open(await file.open());
    await reader.close();
    return reader.header;
  }

  /// Restores [file] into [username]'s local storage.
  ///
  /// Before login ([signedIn] false): installs the backup's device keys,
  /// settings and history, and adopts its key so the same password keeps
  /// working. While signed in: merges history and settings into the current
  /// account; [RestoreResult.identityDiffers] tells the caller whether to
  /// switch to the backup's device keys.
  Future<RestoreResult> restore(
    BackupFile file, {
    required String username,
    required String password,
    required bool signedIn,
  }) async {
    final String account = SecureStorageService.normalizeUsername(username);
    final _Account? current = signedIn ? await _requireAccount() : null;
    if (current != null && current.username != account) {
      throw const BackupMismatchException('请先登录备份所属的账户');
    }
    return _exclusive(() async {
      _setBusy(true);
      _progress = '正在校验备份…';
      _notify();
      final BackupReader reader = await BackupReader.open(await file.open());
      try {
        return await _restore(reader, account, password, current);
      } finally {
        await reader.close();
        _setBusy(false);
      }
    });
  }

  Future<RestoreResult> _restore(
    BackupReader reader,
    String username,
    String password,
    _Account? current,
  ) async {
    final BackupHeader header = reader.header;
    if (header.username != username) {
      throw BackupMismatchException('这个备份属于账户 ${header.username}，不是 $username');
    }
    if (current != null && header.userId != current.userId) {
      throw const BackupMismatchException('这个备份属于同名的另一个账户');
    }
    final Uint8List backupKey = await header.unlock(password);

    final Uint8List? existingKey =
        current?.key ?? await _readKey(username);
    final bool adoptKey = existingKey == null;
    final Uint8List localKey = existingKey ?? backupKey;
    final MessageArchive archive = current?.archive ??
        MessageArchive(files: _openFiles(username), key: localKey);

    _progress = '正在恢复…';
    _notify();
    int files = 0;
    final List<BackupEntry> entries = await reader.readAll(
      backupKey,
      streamIf: (String path) => path.startsWith('files/'),
      onStreamed: (BackupEntry entry) async {
        checkVaultPath(entry.path);
        await archive.writeSealed(entry.path, entry.bytes);
        files += 1;
      },
    );
    final Map<String, Uint8List> byPath = <String, Uint8List>{
      for (final BackupEntry entry in entries) entry.path: entry.bytes,
    };

    DeviceIdentity? backupIdentity;
    final Uint8List? keys = byPath[_keysPath];
    if (keys != null) {
      backupIdentity = SecureStorageService.identityFromJson(
        username,
        requireJsonMap(jsonDecode(utf8.decode(keys)), _keysPath),
      );
    }
    final DeviceIdentity? installed = await _storage.readIdentity(username);
    bool identityRestored = false;
    bool identityDiffers = false;
    if (backupIdentity != null) {
      if (installed == null) {
        await _storage.writeIdentity(backupIdentity);
        identityRestored = true;
      } else {
        identityDiffers = installed.encryptionPublicKeyBase64 !=
            backupIdentity.encryptionPublicKeyBase64;
      }
    }

    final Map<String, String> values = accountValuesFrom(byPath);
    int settings = 0;
    for (final MapEntry<String, String> entry in values.entries) {
      try {
        await _storage.writeAccountValue(username, entry.key, entry.value);
        settings += 1;
      } on ArgumentError {
        // Skip names this version does not accept.
      }
    }

    int mediaItems = 0;
    final MediaBlobStore blobs = createMediaBlobStore(username);
    for (final MapEntry<String, Uint8List> entry in byPath.entries) {
      if (!entry.key.startsWith('ai/media/')) {
        continue;
      }
      final String name = entry.key.substring('ai/media/'.length);
      final int dot = name.indexOf('.');
      final String id = dot < 0 ? name : name.substring(0, dot);
      try {
        checkMediaId(id);
        await blobs.write(id, entry.value);
        mediaItems += 1;
      } on ArgumentError {
        // Not a media entry this version understands.
      }
    }

    final Uint8List? conversations = byPath[_conversationsPath];
    if (conversations != null) {
      await archive.writeSealed(_conversationsPath, conversations);
    }

    int messages = 0;
    final Set<String> conversationIds = <String>{};
    for (final MapEntry<String, Uint8List> entry in byPath.entries) {
      if (!entry.key.startsWith('messages/')) {
        continue;
      }
      checkVaultPath(entry.key);
      final List<ArchivedMessage> records = MessageArchive.decodeMonth(entry.value);
      messages += records.length;
      await archive.importRecords(records);
      conversationIds.addAll(records.map((ArchivedMessage r) => r.conversationId));
    }
    await archive.flush();

    if (adoptKey) {
      // Same key and wrap as the backup: the next backup from this install
      // opens with the same password.
      await _storage.writeVaultValue(username, 'key', base64Encode(backupKey));
      await _storage.writeVaultValue(
        username,
        'wrap',
        jsonEncode(_Wrap(
          userId: header.userId,
          kdf: header.kdf,
          wrappedKey: header.wrappedKey,
        ).toJson()),
      );
    } else if (current != null && current.wrap == null) {
      await _createWrap(current, password);
    }
    if (current != null) {
      markDirty();
    }
    return RestoreResult(
      header: header,
      summary: BackupSummary(
        conversations: conversationIds.length,
        messages: messages,
        settings: settings,
        mediaItems: mediaItems,
        files: files,
      ),
      backupIdentity: backupIdentity,
      identityRestored: identityRestored,
      identityDiffers: identityDiffers,
    );
  }

  // ----------------------------------------------------------------- sync

  /// Fetches every conversation's history and archives what changed.
  Future<void> syncHistory() async {
    final _Account account = await _requireAccount();
    await _exclusive(() async {
      _setBusy(true);
      try {
        await _syncHistory(account);
      } finally {
        _setBusy(false);
      }
    });
  }

  static const int _pageSize = 100;
  static const int _maxPagesPerConversation = 50;

  Future<void> _syncHistory(_Account account) async {
    final List<ConversationView> conversations = await _api.getConversations();
    await account.archive.saveConversations(conversations);
    for (int index = 0; index < conversations.length; index += 1) {
      if (!identical(_account, account)) {
        return;
      }
      _progress = '正在同步聊天记录 ${index + 1}/${conversations.length}';
      _notify();
      await _syncConversation(account, conversations[index].id);
    }
    await account.archive.flush();
    _progress = null;
    _notify();
  }

  Future<void> _syncConversation(_Account account, String conversationId) async {
    final MessageArchive archive = account.archive;
    String? cursor;
    for (int page = 0; page < _maxPagesPerConversation; page += 1) {
      final MessagePage result = await _api.getMessages(
        conversationId: conversationId,
        cursor: cursor,
        limit: _pageSize,
      );
      if (!identical(_account, account)) {
        return;
      }
      final List<MessageView> items = result.items;
      if (items.isEmpty) {
        if (cursor == null) {
          // Nothing visible any more (cleared, or everything deleted).
          await archive.pruneRange(
            conversationId: conversationId,
            after: DateTime.utc(1970),
            present: const <String>{},
          );
        }
        return;
      }
      bool allCurrent = true;
      for (int i = 0; i < items.length; i += 1) {
        final MessageView message = items[i];
        if (await archive.isCurrent(message)) {
          continue;
        }
        if (message.recalled) {
          if (await archive.markRecalled(
            conversationId,
            message.id,
            message.recalledAt!,
          )) {
            allCurrent = false;
          }
          continue;
        }
        if (message.wrappedKey == null) {
          // Sent before this device existed and not in the archive: nothing
          // to fetch, and no reason to keep paging for it.
          continue;
        }
        allCurrent = false;
        // decrypt() archives what it can read.
        await _messages.decrypt(message);
        if (i % 10 == 9) {
          // Let frames render between batches of pure-Dart crypto.
          await Future<void>.delayed(const Duration(milliseconds: 4));
        }
      }
      // Items arrive newest first. A page speaks for the time between its
      // oldest and newest item (the first page also for anything newer, the
      // last page also for anything older).
      final Set<String> present = <String>{for (final MessageView m in items) m.id};
      final bool last = result.nextCursor == null;
      await archive.pruneRange(
        conversationId: conversationId,
        after: last ? DateTime.utc(1970) : items.last.createdAt,
        before: cursor == null ? null : items.first.createdAt,
        present: present,
      );
      if (last || allCurrent) {
        return;
      }
      cursor = result.nextCursor;
    }
  }

  // ------------------------------------------------------------- realtime

  void _handleRealtime(RealtimeEvent event) {
    final MessageArchive? archive = _account?.archive;
    if (archive == null) {
      return;
    }
    if (event is MessageRecalledNotification) {
      unawaited(archive.markRecalled(event.conversationId, event.id, event.recalledAt));
    } else if (event is MessageRemovedNotification) {
      unawaited(archive.remove(event.conversationId, event.id));
    } else if (event is ConversationClearedNotification) {
      unawaited(archive.clearConversation(event.conversationId));
    }
  }

  // -------------------------------------------------------------- helpers

  Future<T> _exclusive<T>(Future<T> Function() operation) {
    final Completer<T> completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await operation());
      } on Object catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  void _setBusy(bool value) {
    _busy = value;
    if (!value) {
      _progress = null;
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _autoTimer?.cancel();
    unawaited(_subscription.cancel());
    _account?.archive.dispose();
    super.dispose();
  }
}
