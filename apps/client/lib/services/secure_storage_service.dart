import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/auth_models.dart';
import '../models/json_helpers.dart';

final class SecureStorageService {
  SecureStorageService({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _currentUsernameKey = 'mywechat.currentUsername';
  final FlutterSecureStorage _storage;
  final X25519 _x25519 = X25519();
  final Ed25519 _ed25519 = Ed25519();

  static String normalizeUsername(String value) => value.trim().toLowerCase();

  String _key(String username, String name) =>
      'mywechat.account.${normalizeUsername(username)}.$name';

  static final RegExp _settingName = RegExp(r'^[a-z][a-zA-Z0-9_.-]{0,120}$');

  /// Per-account app data (AI settings, intent notes, media index). Kept
  /// separate from session keys; logout does not delete it.
  Future<String?> readAccountValue(String username, String name) {
    _checkSettingName(name);
    return _storage.read(key: _key(username, 'data.$name'));
  }

  Future<void> writeAccountValue(String username, String name, String value) async {
    _checkSettingName(name);
    await _storage.write(key: _key(username, 'data.$name'), value: value);
    onAccountDataChanged?.call(normalizeUsername(username));
  }

  Future<void> deleteAccountValue(String username, String name) async {
    _checkSettingName(name);
    await _storage.delete(key: _key(username, 'data.$name'));
    onAccountDataChanged?.call(normalizeUsername(username));
  }

  /// Notified after any account value changes (the backup marks itself
  /// dirty).
  void Function(String username)? onAccountDataChanged;

  /// Every account value of [username], keyed by name.
  Future<Map<String, String>> readAllAccountValues(String username) async {
    final String prefix = _key(username, 'data.');
    final Map<String, String> all = await _storage.readAll();
    return <String, String>{
      for (final MapEntry<String, String> entry in all.entries)
        if (entry.key.startsWith(prefix))
          entry.key.substring(prefix.length): entry.value,
    };
  }

  /// Local-vault key material and backup preferences. Not account values:
  /// they are never written into a backup themselves.
  Future<String?> readVaultValue(String username, String name) {
    _checkSettingName(name);
    return _storage.read(key: _key(username, 'vault.$name'));
  }

  Future<void> writeVaultValue(String username, String name, String value) {
    _checkSettingName(name);
    return _storage.write(key: _key(username, 'vault.$name'), value: value);
  }

  /// Stores a device identity restored from a backup.
  Future<void> writeIdentity(DeviceIdentity identity) => _storage.write(
        key: _key(identity.username, 'identity'),
        value: jsonEncode(_identityJson(identity)),
      );

  /// Forgets the device key pair (used when a restored key was revoked).
  Future<void> deleteIdentity(String username) =>
      _storage.delete(key: _key(username, 'identity'));

  static Map<String, String> _identityJson(DeviceIdentity identity) =>
      <String, String>{
        'encryptionPrivateKey': base64Encode(identity.encryptionPrivateKey),
        'encryptionPublicKey': base64Encode(identity.encryptionPublicKey),
        'signingPrivateKey': base64Encode(identity.signingPrivateKey),
        'signingPublicKey': base64Encode(identity.signingPublicKey),
      };

  /// Parses the identity JSON written by [identityToJson] (also used by
  /// backups). Throws [FormatException] for anything malformed.
  static DeviceIdentity identityFromJson(String username, JsonMap json) =>
      DeviceIdentity(
        username: normalizeUsername(username),
        encryptionPrivateKey: _decode32(requireString(json, 'encryptionPrivateKey')),
        encryptionPublicKey: _decode32(requireString(json, 'encryptionPublicKey')),
        signingPrivateKey: _decode32(requireString(json, 'signingPrivateKey')),
        signingPublicKey: _decode32(requireString(json, 'signingPublicKey')),
      );

  static Map<String, String> identityToJson(DeviceIdentity identity) =>
      _identityJson(identity);

  static void _checkSettingName(String name) {
    if (!_settingName.hasMatch(name)) {
      throw ArgumentError.value(name, 'name', '无效的存储键');
    }
  }

  Future<DeviceIdentity> getOrCreateIdentity(String rawUsername) async {
    final String username = normalizeUsername(rawUsername);
    if (!RegExp(r'^[a-z0-9_]{3,32}$').hasMatch(username)) {
      throw const FormatException('用户名只能包含 3–32 位小写字母、数字或下划线');
    }
    final DeviceIdentity? existing = await readIdentity(username);
    if (existing != null) {
      return existing;
    }

    final SimpleKeyPair encryptionPair = await _x25519.newKeyPair();
    final SimpleKeyPair signingPair = await _ed25519.newKeyPair();
    final List<int> encryptionPrivate =
        await encryptionPair.extractPrivateKeyBytes();
    final SimplePublicKey encryptionPublic =
        await encryptionPair.extractPublicKey();
    final List<int> signingPrivate = await signingPair.extractPrivateKeyBytes();
    final SimplePublicKey signingPublic = await signingPair.extractPublicKey();

    final DeviceIdentity identity = DeviceIdentity(
      username: username,
      encryptionPrivateKey: Uint8List.fromList(encryptionPrivate),
      encryptionPublicKey: Uint8List.fromList(encryptionPublic.bytes),
      signingPrivateKey: Uint8List.fromList(signingPrivate),
      signingPublicKey: Uint8List.fromList(signingPublic.bytes),
    );
    // Persist before register/login. Private keys never enter an API payload.
    await writeIdentity(identity);
    return identity;
  }

  Future<DeviceIdentity?> readIdentity(String rawUsername) async {
    final String username = normalizeUsername(rawUsername);
    final String? encoded = await _storage.read(key: _key(username, 'identity'));
    if (encoded == null) {
      return null;
    }
    try {
      final Object? decoded = jsonDecode(encoded);
      return identityFromJson(username, requireJsonMap(decoded, '设备身份'));
    } on Object catch (error) {
      throw StateError('设备密钥存储已损坏：$error');
    }
  }

  Future<void> saveSession(SessionData session) async {
    final String username = normalizeUsername(session.username);
    // Refresh tokens rotate. Securely persist the replacement first, then make
    // the corresponding access token/current account visible to the app.
    await _storage.write(
      key: _key(username, 'refreshToken'),
      value: session.refreshToken,
    );
    await _storage.write(
      key: _key(username, 'accessToken'),
      value: session.accessToken,
    );
    await _storage.write(
      key: _key(username, 'accessTokenExpiresAt'),
      value: session.accessTokenExpiresAt.toUtc().toIso8601String(),
    );
    await _storage.write(
      key: _key(username, 'user'),
      value: jsonEncode(session.user.toJson()),
    );
    await _storage.write(
      key: _key(username, 'device'),
      value: jsonEncode(session.device.toJson()),
    );
    await _storage.write(key: _currentUsernameKey, value: username);
  }

  Future<SessionData?> restoreSession() async {
    final String? username = await _storage.read(key: _currentUsernameKey);
    if (username == null || username.isEmpty) {
      return null;
    }
    final List<String?> values = await Future.wait(<Future<String?>>[
      _storage.read(key: _key(username, 'accessToken')),
      _storage.read(key: _key(username, 'refreshToken')),
      _storage.read(key: _key(username, 'accessTokenExpiresAt')),
      _storage.read(key: _key(username, 'user')),
      _storage.read(key: _key(username, 'device')),
    ]);
    if (values.any((String? value) => value == null)) {
      return null;
    }
    try {
      final Object? userJson = jsonDecode(values[3]!);
      final Object? deviceJson = jsonDecode(values[4]!);
      return SessionData(
        username: normalizeUsername(username),
        accessToken: values[0]!,
        refreshToken: values[1]!,
        accessTokenExpiresAt: DateTime.parse(values[2]!),
        user: UserProfile.fromJson(requireJsonMap(userJson, 'user')),
        device: AuthDevice.fromJson(requireJsonMap(deviceJson, 'device')),
      );
    } on Object catch (error) {
      throw StateError('会话存储已损坏：$error');
    }
  }

  Future<void> clearSessionTokens([String? rawUsername]) async {
    final String? savedUsername =
        rawUsername ?? await _storage.read(key: _currentUsernameKey);
    if (savedUsername == null || savedUsername.isEmpty) {
      return;
    }
    final String username = normalizeUsername(savedUsername);
    await Future.wait(<Future<void>>[
      _storage.delete(key: _key(username, 'accessToken')),
      _storage.delete(key: _key(username, 'refreshToken')),
      _storage.delete(key: _key(username, 'accessTokenExpiresAt')),
      _storage.delete(key: _key(username, 'user')),
      _storage.delete(key: _key(username, 'device')),
    ]);
    final String? current = await _storage.read(key: _currentUsernameKey);
    if (current == username) {
      await _storage.delete(key: _currentUsernameKey);
    }
    // Deliberately retain account-scoped identity keys. A later login presents
    // the same public bundle and remains the same server-side device.
  }

  static Uint8List _decode32(String value) {
    final Uint8List bytes = base64Decode(value);
    if (bytes.length != 32 || base64Encode(bytes) != value) {
      throw const FormatException('密钥不是 canonical 32-byte Base64');
    }
    return bytes;
  }
}
