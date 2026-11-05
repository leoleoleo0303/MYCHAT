import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import 'api_client.dart';

FirebaseOptions get _firebaseOptions => FirebaseOptions(
      apiKey: AppConfig.firebaseApiKey,
      appId: AppConfig.firebaseAppId,
      messagingSenderId: AppConfig.firebaseMessagingSenderId,
      projectId: AppConfig.firebaseProjectId,
      authDomain: AppConfig.firebaseAuthDomain,
      storageBucket: AppConfig.firebaseStorageBucket,
    );

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage _) async {
  if (!AppConfig.firebaseConfigured) {
    return;
  }
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(options: _firebaseOptions);
    }
  } on Object {
    // Background delivery must never block app startup or perform UI work.
  }
}

final class PushEvent {
  const PushEvent({
    required this.messageId,
    required this.conversationId,
    required this.openedFromNotification,
  });

  final String messageId;
  final String conversationId;
  final bool openedFromNotification;
}

final class PushNotificationService {
  final StreamController<PushEvent> _events =
      StreamController<PushEvent>.broadcast();
  FirebaseMessaging? _messaging;
  Future<bool>? _initialization;
  StreamSubscription<String>? _tokenRefreshSubscription;
  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  final Set<Future<void>> _tokenRegistrations = <Future<void>>{};
  ApiClient? _sessionApi;
  int _sessionEpoch = 0;
  bool _enabled = AppConfig.firebaseConfigured && AppConfig.supportsPush;
  bool _initialized = false;
  bool _disposed = false;

  static bool _backgroundHandlerRegistered = false;

  Stream<PushEvent> get events => _events.stream;
  bool get enabled => _enabled && !_disposed;
  bool get initialized => _initialized;

  Future<bool> initialize() {
    final Future<bool>? running = _initialization;
    if (running != null) {
      return running;
    }
    if (!_enabled || _disposed) {
      return Future<bool>.value(false);
    }
    final Future<bool> pending = _initializeSafely();
    _initialization = pending;
    return pending;
  }

  Future<bool> _initializeSafely() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: _firebaseOptions);
      }
      if (!_backgroundHandlerRegistered) {
        FirebaseMessaging.onBackgroundMessage(
          firebaseMessagingBackgroundHandler,
        );
        _backgroundHandlerRegistered = true;
      }
      _messaging = FirebaseMessaging.instance;
      _initialized = true;
      return true;
    } on Object {
      _enabled = false;
      _initialized = false;
      _messaging = null;
      return false;
    }
  }

  Future<void> startForSession(ApiClient api) async {
    if (_disposed || api.session == null) {
      return;
    }

    _sessionEpoch += 1;
    final int epoch = _sessionEpoch;
    _sessionApi = api;
    await _cancelSessionSubscriptions();
    await _waitForTokenRegistrations();
    if (!_isCurrentSession(api, epoch) || !await initialize()) {
      return;
    }
    if (!_isCurrentSession(api, epoch)) {
      return;
    }
    final FirebaseMessaging messaging = _messaging!;

    // The server sends through FCM HTTP v1 `message.token`, which needs a
    // standard registration token. The replacement register()/onRegistered API
    // yields a Firebase Installation ID instead, so keep the token API until the
    // server is migrated and verified on real devices.
    // ignore: deprecated_member_use
    _tokenRefreshSubscription = messaging.onTokenRefresh.listen(
      (String token) {
        unawaited(_trackTokenRegistration(api, token, epoch));
      },
    );
    _foregroundSubscription = FirebaseMessaging.onMessage.listen(
      (RemoteMessage message) {
        if (_isCurrentSession(api, epoch)) {
          _emitPushEvent(message, openedFromNotification: false);
        }
      },
    );
    _openedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
      (RemoteMessage message) {
        if (_isCurrentSession(api, epoch)) {
          _emitPushEvent(message, openedFromNotification: true);
        }
      },
    );

    try {
      await messaging.requestPermission();
    } on Object {
      // Permission or platform failures disable this start attempt only.
    }
    if (!_isCurrentSession(api, epoch)) {
      return;
    }

    try {
      // See the onTokenRefresh note above for why the token API is retained.
      // ignore: deprecated_member_use
      final String? token = await messaging.getToken(
        vapidKey: kIsWeb ? AppConfig.webPushVapidKey : null,
      );
      if (token != null) {
        await _trackTokenRegistration(api, token, epoch);
      }
    } on Object {
      // FCM token acquisition and a server-side 503 are non-blocking.
    }
    if (!_isCurrentSession(api, epoch)) {
      return;
    }

    try {
      final RemoteMessage? initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null && _isCurrentSession(api, epoch)) {
        _emitPushEvent(initialMessage, openedFromNotification: true);
      }
    } on Object {
      // Initial notification retrieval is best effort.
    }
  }

  Future<void> _trackTokenRegistration(
    ApiClient api,
    String token,
    int epoch,
  ) {
    late final Future<void> pending;
    pending = _registerToken(api, token, epoch).whenComplete(() {
      _tokenRegistrations.remove(pending);
    });
    _tokenRegistrations.add(pending);
    return pending;
  }

  Future<void> _registerToken(
    ApiClient api,
    String token,
    int epoch,
  ) async {
    if (token.trim().isEmpty || !_isCurrentSession(api, epoch)) {
      return;
    }
    try {
      await api.registerFcmToken(token);
    } on Object {
      // Registration remains best effort when FCM is disabled server-side.
    }
  }

  bool _isCurrentSession(ApiClient api, int epoch) =>
      !_disposed &&
      epoch == _sessionEpoch &&
      identical(_sessionApi, api) &&
      api.session != null;

  void _emitPushEvent(
    RemoteMessage message, {
    required bool openedFromNotification,
  }) {
    final PushEvent? event = _parsePushEvent(
      message.data,
      openedFromNotification: openedFromNotification,
    );
    if (event != null && !_events.isClosed) {
      _events.add(event);
    }
  }

  static PushEvent? _parsePushEvent(
    Map<String, dynamic> data, {
    required bool openedFromNotification,
  }) {
    final Object? version = data['version'];
    final Object? rawMessageId = data['messageId'];
    final Object? rawConversationId = data['conversationId'];
    if (data['type'] != 'MESSAGE_NEW' ||
        (version != 1 && version != '1') ||
        rawMessageId is! String ||
        rawConversationId is! String) {
      return null;
    }
    final String messageId = rawMessageId.trim();
    final String conversationId = rawConversationId.trim();
    if (messageId.isEmpty || conversationId.isEmpty) {
      return null;
    }
    return PushEvent(
      messageId: messageId,
      conversationId: conversationId,
      openedFromNotification: openedFromNotification,
    );
  }

  Future<void> stopForSession() async {
    final ApiClient? api = _sessionApi;
    _sessionApi = null;
    _sessionEpoch += 1;
    final int stopEpoch = _sessionEpoch;
    await _cancelSessionSubscriptions();
    await _waitForTokenRegistrations();
    if (stopEpoch != _sessionEpoch) {
      return;
    }
    if (api != null && api.session != null) {
      try {
        await api.removeFcmToken();
      } on Object {
        // Local logout must continue when token removal fails.
      }
    }
  }

  Future<void> _waitForTokenRegistrations() async {
    final List<Future<void>> pending =
        List<Future<void>>.of(_tokenRegistrations);
    for (final Future<void> registration in pending) {
      try {
        await registration;
      } on Object {
        // Token registration is best effort.
      }
    }
  }

  Future<void> _cancelSessionSubscriptions() async {
    final StreamSubscription<String>? tokenSubscription =
        _tokenRefreshSubscription;
    final StreamSubscription<RemoteMessage>? foregroundSubscription =
        _foregroundSubscription;
    final StreamSubscription<RemoteMessage>? openedSubscription =
        _openedSubscription;
    _tokenRefreshSubscription = null;
    _foregroundSubscription = null;
    _openedSubscription = null;

    for (final Future<void> cancellation in <Future<void>>[
      if (tokenSubscription != null) tokenSubscription.cancel(),
      if (foregroundSubscription != null) foregroundSubscription.cancel(),
      if (openedSubscription != null) openedSubscription.cancel(),
    ]) {
      try {
        await cancellation;
      } on Object {
        // Continue releasing the remaining subscriptions.
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _sessionApi = null;
    _sessionEpoch += 1;
    await _cancelSessionSubscriptions();
    await _waitForTokenRegistrations();
    await _events.close();
  }
}
