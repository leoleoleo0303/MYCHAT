import 'package:flutter/foundation.dart';

final class AppConfig {
  AppConfig._();

  static const String _definedApiBase = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://localhost:3000/api',
  );
  static const String _definedRealtimeUrl = String.fromEnvironment(
    'REALTIME_URL',
  );

  static const String _definedRealtimePath = String.fromEnvironment(
    'REALTIME_PATH',
  );

  static final String apiBaseUrl = _withoutTrailingSlash(_definedApiBase);

  /// Socket.IO namespace URL (`<origin>/realtime`).
  static final String realtimeUrl = _definedRealtimeUrl.trim().isNotEmpty
      ? _withoutTrailingSlash(_definedRealtimeUrl.trim())
      : '${_apiOrigin(apiBaseUrl)}/realtime';

  /// Engine.IO HTTP path. Follows the API's path prefix, so
  /// `https://host/chat/api` uses `/chat/socket.io` behind a reverse proxy.
  static final String realtimePath = _definedRealtimePath.trim().isNotEmpty
      ? _definedRealtimePath.trim()
      : socketPathForApiBase(apiBaseUrl);

  @visibleForTesting
  static String socketPathForApiBase(String apiBase) {
    final String path = Uri.parse(apiBase).path.replaceFirst(RegExp(r'/+$'), '');
    final String prefix =
        path.endsWith('/api') ? path.substring(0, path.length - 4) : '';
    return '$prefix/socket.io';
  }

  static const String stunUrl = String.fromEnvironment(
    'STUN_URL',
    defaultValue: 'stun:stun.l.google.com:19302',
  );
  static const String turnUrl = String.fromEnvironment('TURN_URL');
  static const String turnUsername = String.fromEnvironment('TURN_USERNAME');
  static const String turnPassword = String.fromEnvironment('TURN_PASSWORD');

  static const String firebaseApiKey = String.fromEnvironment(
    'FIREBASE_API_KEY',
  );
  static const String firebaseAppId = String.fromEnvironment(
    'FIREBASE_APP_ID',
  );
  static const String firebaseMessagingSenderId = String.fromEnvironment(
    'FIREBASE_MESSAGING_SENDER_ID',
  );
  static const String firebaseProjectId = String.fromEnvironment(
    'FIREBASE_PROJECT_ID',
  );
  static const String firebaseAuthDomain = String.fromEnvironment(
    'FIREBASE_AUTH_DOMAIN',
  );
  static const String firebaseStorageBucket = String.fromEnvironment(
    'FIREBASE_STORAGE_BUCKET',
  );
  static const String webPushVapidKey = String.fromEnvironment(
    'WEB_PUSH_VAPID_KEY',
  );

  static bool get firebaseConfigured =>
      firebaseApiKey.trim().isNotEmpty &&
      firebaseAppId.trim().isNotEmpty &&
      firebaseMessagingSenderId.trim().isNotEmpty &&
      firebaseProjectId.trim().isNotEmpty &&
      firebaseAuthDomain.trim().isNotEmpty &&
      firebaseStorageBucket.trim().isNotEmpty &&
      (!kIsWeb || webPushVapidKey.trim().isNotEmpty);

  // AES-GCM adds a 12-byte nonce and a 16-byte tag. The server's default
  // encrypted-file limit is 25 MiB, so plaintext must stay 28 bytes below it.
  static const int maxPlainFileBytes = int.fromEnvironment(
    'MAX_PLAINTEXT_FILE_BYTES',
    defaultValue: 25 * 1024 * 1024 - 28,
  );
  static const int maxAvatarBytes = int.fromEnvironment(
    'MAX_AVATAR_BYTES',
    defaultValue: 2 * 1024 * 1024,
  );
  static const int maxTextUtf8Bytes = 16 * 1024;

  static bool get isDesktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  static bool get isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// firebase_messaging has no Windows or Linux implementation. Desktop builds
  /// receive messages through the realtime socket while the app is running.
  static bool get supportsPush =>
      kIsWeb ||
      isMobile ||
      defaultTargetPlatform == TargetPlatform.macOS;

  /// mobile_scanner has no Windows or Linux implementation; desktop users
  /// paste the invite link instead.
  static bool get supportsQrScanner =>
      kIsWeb ||
      isMobile ||
      defaultTargetPlatform == TargetPlatform.macOS;

  static String get devicePlatform {
    if (kIsWeb) {
      return 'WEB';
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => 'IOS',
      TargetPlatform.android => 'ANDROID',
      TargetPlatform.windows ||
      TargetPlatform.linux ||
      TargetPlatform.macOS =>
        'DESKTOP',
      _ => 'OTHER',
    };
  }

  static String get defaultDeviceName {
    if (kIsWeb) {
      return 'Web 浏览器';
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => 'iPhone / iPad',
      TargetPlatform.android => 'Android 设备',
      TargetPlatform.windows => 'Windows 电脑',
      TargetPlatform.linux => 'Linux 电脑',
      TargetPlatform.macOS => 'Mac 电脑',
      _ => '其他设备',
    };
  }

  static String _apiOrigin(String value) {
    final Uri uri = Uri.parse(value);
    if (!uri.hasScheme || uri.host.isEmpty) {
      throw const FormatException('API_BASE_URL 必须是绝对 HTTP(S) URL');
    }
    return uri
        .replace(path: '', query: null, fragment: null)
        .toString()
        .replaceFirst(RegExp(r'/$'), '');
  }

  static String _withoutTrailingSlash(String value) =>
      value.replaceFirst(RegExp(r'/+$'), '');
}
