import 'json_helpers.dart';
import 'user_models.dart';

final class LastMessageSummary {
  const LastMessageSummary({
    required this.id,
    required this.clientMessageId,
    required this.senderUserId,
    required this.kind,
    required this.protocolVersion,
    required this.createdAt,
    this.recalledAt,
  });

  factory LastMessageSummary.fromJson(JsonMap json) => LastMessageSummary(
        id: requireString(json, 'id'),
        clientMessageId: requireString(json, 'clientMessageId'),
        senderUserId: requireString(json, 'senderUserId'),
        kind: requireString(json, 'kind'),
        protocolVersion: requireString(json, 'protocolVersion'),
        createdAt: requireDateTime(json, 'createdAt'),
        recalledAt: optionalDateTime(json, 'recalledAt'),
      );

  final String id;
  final String clientMessageId;
  final String senderUserId;
  final String kind;
  final String protocolVersion;
  final DateTime createdAt;
  final DateTime? recalledAt;
}

/// Circle metadata embedded in a GROUP conversation.
final class ConversationCircle {
  const ConversationCircle({
    required this.id,
    required this.name,
    required this.memberCount,
    required this.role,
  });

  factory ConversationCircle.fromJson(JsonMap json) => ConversationCircle(
        id: requireString(json, 'id'),
        name: requireString(json, 'name'),
        memberCount: requireInt(json, 'memberCount'),
        role: requireString(json, 'role'),
      );

  final String id;
  final String name;
  final int memberCount;
  final String role;
}

final class ConversationView {
  const ConversationView({
    required this.id,
    required this.type,
    required this.otherUser,
    required this.lastMessage,
    required this.createdAt,
    required this.updatedAt,
    this.circle,
    this.otherUserRemark,
    this.unreadCount = 0,
  });

  factory ConversationView.fromJson(JsonMap json) {
    final Object? lastMessageJson = json['lastMessage'];
    final Object? otherUserJson = json['otherUser'];
    final Object? circleJson = json['circle'];
    final String type = requireString(json, 'type');
    final ConversationView view = ConversationView(
      id: requireString(json, 'id'),
      type: type,
      otherUser: otherUserJson == null
          ? null
          : PublicUser.fromJson(requireJsonMap(otherUserJson, 'otherUser')),
      circle: circleJson == null
          ? null
          : ConversationCircle.fromJson(requireJsonMap(circleJson, 'circle')),
      lastMessage: lastMessageJson == null
          ? null
          : LastMessageSummary.fromJson(
              requireJsonMap(lastMessageJson, 'lastMessage'),
            ),
      otherUserRemark: optionalString(json, 'otherUserRemark'),
      unreadCount: optionalInt(json, 'unreadCount') ?? 0,
      createdAt: requireDateTime(json, 'createdAt'),
      updatedAt: requireDateTime(json, 'updatedAt'),
    );
    if (view.isGroup ? view.circle == null : view.otherUser == null) {
      throw const FormatException('会话缺少对方用户或圈子信息');
    }
    return view;
  }

  final String id;
  final String type;

  /// Set for DIRECT conversations, null for circles.
  final PublicUser? otherUser;

  /// Set for GROUP (circle) conversations.
  final ConversationCircle? circle;
  final LastMessageSummary? lastMessage;
  final String? otherUserRemark;
  final int unreadCount;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isGroup => type == 'GROUP';

  String get displayName => isGroup
      ? circle!.name
      : otherUserRemark ?? otherUser!.displayName;

  ConversationView copyWith({int? unreadCount}) => ConversationView(
        id: id,
        type: type,
        otherUser: otherUser,
        circle: circle,
        lastMessage: lastMessage,
        otherUserRemark: otherUserRemark,
        unreadCount: unreadCount ?? this.unreadCount,
        createdAt: createdAt,
        updatedAt: updatedAt,
      );
}
