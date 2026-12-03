import 'dart:async';

import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/app_config.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/realtime_models.dart';

final class RealtimeService {
  final StreamController<RealtimeEvent> _events =
      StreamController<RealtimeEvent>.broadcast();
  io.Socket? _socket;
  String? _token;
  bool _stopping = false;

  Stream<RealtimeEvent> get events => _events.stream;
  bool get isConnected => _socket?.connected ?? false;

  void connect(String accessToken) {
    if (_token == accessToken && _socket != null) {
      if (!(_socket?.connected ?? false)) {
        _socket?.connect();
      }
      return;
    }
    _disposeSocket();
    _stopping = false;
    _token = accessToken;
    final io.Socket socket = io.io(
      AppConfig.realtimeUrl,
      io.OptionBuilder()
          .setPath(AppConfig.realtimePath)
          .setTransports(<String>['websocket'])
          .setAuth(<String, dynamic>{'token': 'Bearer $accessToken'})
          .disableAutoConnect()
          .enableForceNew()
          // Keep retrying: a server restart (deploy) or a network switch must
          // not leave the client offline until the app is restarted.
          .setReconnectionAttempts(double.infinity)
          .setReconnectionDelay(1000)
          .setReconnectionDelayMax(10000)
          .setRandomizationFactor(0.5)
          .build(),
    );
    _socket = socket;
    socket.onConnect((Object? _) {
      if (!_events.isClosed) {
        _events.add(const RealtimeConnected());
      }
    });
    socket.on('message:new', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => MessageNotification.fromJson(json),
      );
    });
    socket.on('message:receipts', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => ReceiptNotification.fromJson(json),
      );
    });
    socket.on('message:recalled', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => MessageRecalledNotification.fromJson(json),
      );
    });
    socket.on('message:removed', (Object? data) {
      _parseAndAdd(data, (JsonMap json) => MessageRemovedNotification.fromJson(json));
    });
    socket.on('message:edited', (Object? data) {
      _parseAndAdd(data, (JsonMap json) => MessageEditedNotification.fromJson(json));
    });
    socket.on('conversation:cleared', (Object? data) {
      _parseAndAdd(data, (JsonMap json) => ConversationClearedNotification.fromJson(json));
    });
    socket.on('friends:changed', (Object? _) {
      if (!_events.isClosed) {
        _events.add(const FriendsChangedNotification());
      }
    });
    socket.on('conversation:unread', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => UnreadNotification.fromJson(json),
      );
    });
    socket.on('circle:changed', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => CircleChangedNotification.fromJson(json),
      );
    });
    socket.on('circle:posts', (Object? data) {
      _parseAndAdd(
        data,
        (JsonMap json) => CirclePostsNotification.fromJson(json),
      );
    });
    for (final String eventName in <String>[
      'call:offer',
      'call:answer',
      'call:ice',
      'call:end',
    ]) {
      socket.on(eventName, (Object? data) {
        _parseAndAdd(
          data,
          (JsonMap json) => CallSignal.fromJson(eventName, json),
        );
      });
    }
    socket.on('connect:error', _handleProblem);
    socket.on('connect_error', _handleProblem);
    socket.on('exception', _handleProblem);
    socket.onDisconnect((Object? reason) {
      if (!_stopping && !_events.isClosed) {
        _events.add(RealtimeDisconnected(reason?.toString() ?? '连接已断开'));
      }
    });
    socket.connect();
  }

  void reconnect() {
    final String? token = _token;
    if (token != null) {
      connect(token);
    }
  }

  void sendReceiptUpdate({
    required String conversationId,
    required List<String> messageIds,
    required MessageReceiptStatus status,
  }) {
    if (messageIds.isEmpty || messageIds.length > 100) {
      throw RangeError.range(messageIds.length, 1, 100, 'messageIds.length');
    }
    if (status == MessageReceiptStatus.sent) {
      throw ArgumentError.value(status, 'status', '只能更新为 DELIVERED 或 READ');
    }
    _emit('message:receipts:update', <String, dynamic>{
      'conversationId': conversationId,
      'messageIds': List<String>.of(messageIds, growable: false),
      'status': status.wireValue,
    });
  }

  void sendCallOffer({
    required String callId,
    required String conversationId,
    required String targetUserId,
    required String sdp,
    required CallMediaType mediaType,
  }) {
    _emit('call:offer', <String, dynamic>{
      'callId': callId,
      'conversationId': conversationId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'mediaType': mediaType.wireValue,
    });
  }

  void sendCallAnswer({
    required String callId,
    required String conversationId,
    required String targetUserId,
    required String sdp,
    required CallMediaType mediaType,
  }) {
    _emit('call:answer', <String, dynamic>{
      'callId': callId,
      'conversationId': conversationId,
      'targetUserId': targetUserId,
      'sdp': sdp,
      'mediaType': mediaType.wireValue,
    });
  }

  void sendIce({
    required String callId,
    required String conversationId,
    required String targetUserId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    _emit('call:ice', <String, dynamic>{
      'callId': callId,
      'conversationId': conversationId,
      'targetUserId': targetUserId,
      'candidate': candidate,
      if (sdpMid != null) 'sdpMid': sdpMid,
      if (sdpMLineIndex != null) 'sdpMLineIndex': sdpMLineIndex,
    });
  }

  void sendCallEnd({
    required String callId,
    required String conversationId,
    required String targetUserId,
    String? reason,
  }) {
    _emit('call:end', <String, dynamic>{
      'callId': callId,
      'conversationId': conversationId,
      'targetUserId': targetUserId,
      if (reason != null) 'reason': reason,
    });
  }

  void _emit(String event, JsonMap payload) {
    final io.Socket? socket = _socket;
    if (socket == null || !socket.connected) {
      throw StateError('实时连接不可用');
    }
    socket.emit(event, payload);
  }

  void _parseAndAdd(
    Object? data,
    RealtimeEvent Function(JsonMap json) parser,
  ) {
    try {
      _events.add(parser(requireJsonMap(data, '实时事件')));
    } on Object catch (error) {
      _events.add(RealtimeProblem('实时事件格式无效：$error'));
    }
  }

  void _handleProblem(Object? data) {
    if (_events.isClosed) {
      return;
    }
    if (data is Map<Object?, Object?>) {
      try {
        final JsonMap json = requireJsonMap(data, '实时错误');
        final Object? rawMessage = json['message'];
        final Object? rawStatus = json['statusCode'];
        final String message = switch (rawMessage) {
          final String value => value,
          final List<Object?> values => values.whereType<String>().join('；'),
          _ => '实时连接发生错误',
        };
        _events.add(
          RealtimeProblem(
            message,
            statusCode: rawStatus is int ? rawStatus : null,
          ),
        );
        return;
      } on Object {
        // Fall through to the generic non-sensitive error text below.
      }
    }
    _events.add(RealtimeProblem(data?.toString() ?? '实时连接发生错误'));
  }

  void stop() {
    _stopping = true;
    _token = null;
    _disposeSocket();
  }

  void _disposeSocket() {
    final io.Socket? socket = _socket;
    _socket = null;
    if (socket != null) {
      socket.clearListeners();
      socket.disconnect();
      socket.dispose();
    }
  }

  Future<void> dispose() async {
    stop();
    await _events.close();
  }
}
