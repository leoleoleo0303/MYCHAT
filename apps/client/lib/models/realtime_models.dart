import 'json_helpers.dart';
import 'message_models.dart';

enum CallMediaType {
  audio('AUDIO'),
  video('VIDEO');

  const CallMediaType(this.wireValue);
  final String wireValue;

  static CallMediaType fromWire(String value) => switch (value) {
        'AUDIO' => CallMediaType.audio,
        'VIDEO' => CallMediaType.video,
        _ => throw FormatException('未知通话媒体类型：$value'),
      };
}

sealed class RealtimeEvent {
  const RealtimeEvent();
}

final class MessageNotification extends RealtimeEvent {
  const MessageNotification({
    required this.id,
    required this.clientMessageId,
    required this.conversationId,
    required this.senderUserId,
    required this.senderDeviceId,
    required this.kind,
    required this.protocolVersion,
    required this.createdAt,
  });

  factory MessageNotification.fromJson(JsonMap json) => MessageNotification(
        id: requireString(json, 'id'),
        clientMessageId: requireString(json, 'clientMessageId'),
        conversationId: requireString(json, 'conversationId'),
        senderUserId: requireString(json, 'senderUserId'),
        senderDeviceId: requireString(json, 'senderDeviceId'),
        kind: requireString(json, 'kind'),
        protocolVersion: requireString(json, 'protocolVersion'),
        createdAt: requireDateTime(json, 'createdAt'),
      );

  final String id;
  final String clientMessageId;
  final String conversationId;
  final String senderUserId;
  final String senderDeviceId;
  final String kind;
  final String protocolVersion;
  final DateTime createdAt;
}

final class ReceiptNotification extends RealtimeEvent {
  const ReceiptNotification({
    required this.conversationId,
    required this.recipientUserId,
    required this.receipts,
  });

  factory ReceiptNotification.fromJson(JsonMap json) => ReceiptNotification(
        conversationId: requireString(json, 'conversationId'),
        recipientUserId: requireString(json, 'recipientUserId'),
        receipts: parseObjectList<MessageReceiptUpdate>(
          json['receipts'],
          MessageReceiptUpdate.fromJson,
          'receipts',
        ),
      );

  final String conversationId;
  final String recipientUserId;
  final List<MessageReceiptUpdate> receipts;
}

final class MessageRecalledNotification extends RealtimeEvent {
  const MessageRecalledNotification({
    required this.id,
    required this.conversationId,
    required this.recalledAt,
  });

  factory MessageRecalledNotification.fromJson(JsonMap json) =>
      MessageRecalledNotification(
        id: requireString(json, 'id'),
        conversationId: requireString(json, 'conversationId'),
        recalledAt: requireDateTime(json, 'recalledAt'),
      );

  final String id;
  final String conversationId;
  final DateTime recalledAt;
}

/// Friend requests or friendships of the current user changed; refetch.
final class FriendsChangedNotification extends RealtimeEvent {
  const FriendsChangedNotification();
}

/// Deleted for everyone (`scope == 'all'`) or hidden for me (`'me'`).
final class MessageRemovedNotification extends RealtimeEvent {
  const MessageRemovedNotification({
    required this.id,
    required this.conversationId,
    required this.scope,
  });

  factory MessageRemovedNotification.fromJson(JsonMap json) =>
      MessageRemovedNotification(
        id: requireString(json, 'id'),
        conversationId: requireString(json, 'conversationId'),
        scope: requireString(json, 'scope'),
      );

  final String id;
  final String conversationId;
  final String scope;
}

final class MessageEditedNotification extends RealtimeEvent {
  const MessageEditedNotification({
    required this.id,
    required this.conversationId,
  });

  factory MessageEditedNotification.fromJson(JsonMap json) =>
      MessageEditedNotification(
        id: requireString(json, 'id'),
        conversationId: requireString(json, 'conversationId'),
      );

  final String id;
  final String conversationId;
}

final class ConversationClearedNotification extends RealtimeEvent {
  const ConversationClearedNotification({required this.conversationId});

  factory ConversationClearedNotification.fromJson(JsonMap json) =>
      ConversationClearedNotification(
        conversationId: requireString(json, 'conversationId'),
      );

  final String conversationId;
}

final class UnreadNotification extends RealtimeEvent {
  const UnreadNotification({
    required this.conversationId,
    required this.unreadCount,
    required this.totalUnreadCount,
  });

  factory UnreadNotification.fromJson(JsonMap json) => UnreadNotification(
        conversationId: requireString(json, 'conversationId'),
        unreadCount: requireInt(json, 'unreadCount'),
        totalUnreadCount: requireInt(json, 'totalUnreadCount'),
      );

  final String conversationId;
  final int unreadCount;
  final int totalUnreadCount;
}

final class CallSignal extends RealtimeEvent {
  const CallSignal({
    required this.eventName,
    required this.callId,
    required this.conversationId,
    required this.targetUserId,
    required this.senderUserId,
    required this.senderDeviceId,
    this.sdp,
    this.mediaType,
    this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
    this.reason,
  });

  factory CallSignal.fromJson(String eventName, JsonMap json) => CallSignal(
        eventName: eventName,
        callId: requireString(json, 'callId'),
        conversationId: requireString(json, 'conversationId'),
        targetUserId: requireString(json, 'targetUserId'),
        senderUserId: requireString(json, 'callerUserId'),
        senderDeviceId: requireString(json, 'callerDeviceId'),
        sdp: optionalString(json, 'sdp'),
        mediaType: json['mediaType'] == null
            ? null
            : CallMediaType.fromWire(requireString(json, 'mediaType')),
        candidate: optionalString(json, 'candidate'),
        sdpMid: optionalString(json, 'sdpMid'),
        sdpMLineIndex: optionalInt(json, 'sdpMLineIndex'),
        reason: optionalString(json, 'reason'),
      );

  final String eventName;
  final String callId;
  final String conversationId;
  final String targetUserId;
  final String senderUserId;
  final String senderDeviceId;
  final String? sdp;
  final CallMediaType? mediaType;
  final String? candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;
  final String? reason;
}

/// Circle metadata, membership, or join requests changed; refetch.
final class CircleChangedNotification extends RealtimeEvent {
  const CircleChangedNotification({
    required this.circleId,
    required this.conversationId,
  });

  factory CircleChangedNotification.fromJson(JsonMap json) =>
      CircleChangedNotification(
        circleId: requireString(json, 'circleId'),
        conversationId: optionalString(json, 'conversationId'),
      );

  final String circleId;
  final String? conversationId;
}

/// A post or comment changed in a circle feed.
final class CirclePostsNotification extends RealtimeEvent {
  const CirclePostsNotification({required this.circleId, required this.postId});

  factory CirclePostsNotification.fromJson(JsonMap json) =>
      CirclePostsNotification(
        circleId: requireString(json, 'circleId'),
        postId: requireString(json, 'postId'),
      );

  final String circleId;
  final String postId;
}

final class RealtimeProblem extends RealtimeEvent {
  const RealtimeProblem(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
}

/// The socket (re)connected; earlier connection errors are resolved.
final class RealtimeConnected extends RealtimeEvent {
  const RealtimeConnected();
}

final class RealtimeDisconnected extends RealtimeEvent {
  const RealtimeDisconnected(this.reason);
  final String reason;
}
