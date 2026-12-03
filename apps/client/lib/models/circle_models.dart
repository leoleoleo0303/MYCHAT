import 'json_helpers.dart';
import 'message_models.dart';
import 'user_models.dart';

const List<String> circleMessageLevels = <String>['公开', '一级加密', '二级加密', '三级加密'];

String circleMessageContext(String circleId, int level) =>
    'circle-post:$circleId:$level';

enum CircleVisibility {
  public('PUBLIC', '公开'),
  private('PRIVATE', '私密');

  const CircleVisibility(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static CircleVisibility fromWire(String value) => switch (value) {
    'PUBLIC' => CircleVisibility.public,
    'PRIVATE' => CircleVisibility.private,
    _ => throw FormatException('未知圈子可见性：$value'),
  };
}

enum CircleJoinMode {
  open('OPEN', '直接加入'),
  approval('APPROVAL', '需要审核');

  const CircleJoinMode(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static CircleJoinMode fromWire(String value) => switch (value) {
    'OPEN' => CircleJoinMode.open,
    'APPROVAL' => CircleJoinMode.approval,
    _ => throw FormatException('未知加入方式：$value'),
  };
}

enum CircleRole {
  owner('OWNER', '圈主'),
  admin('ADMIN', '管理员'),
  member('MEMBER', '成员');

  const CircleRole(this.wireValue, this.label);
  final String wireValue;
  final String label;

  bool get canManage => this == CircleRole.owner || this == CircleRole.admin;

  static CircleRole fromWire(String value) => switch (value) {
    'OWNER' => CircleRole.owner,
    'ADMIN' => CircleRole.admin,
    'MEMBER' => CircleRole.member,
    _ => throw FormatException('未知圈子角色：$value'),
  };
}

final class CircleView {
  const CircleView({
    required this.id,
    required this.conversationId,
    required this.name,
    required this.description,
    required this.visibility,
    required this.joinMode,
    required this.ownerUserId,
    required this.memberCount,
    required this.maxMembers,
    required this.myRole,
    required this.joinRequestStatus,
    required this.pendingRequestCount,
    required this.createdAt,
    required this.updatedAt,
    this.myAccessLevel = 0,
  });

  factory CircleView.fromJson(JsonMap json) {
    final String? role = optionalString(json, 'myRole');
    return CircleView(
      id: requireString(json, 'id'),
      conversationId: optionalString(json, 'conversationId'),
      name: requireString(json, 'name'),
      description: requireString(json, 'description'),
      visibility: CircleVisibility.fromWire(requireString(json, 'visibility')),
      joinMode: CircleJoinMode.fromWire(requireString(json, 'joinMode')),
      ownerUserId: requireString(json, 'ownerUserId'),
      memberCount: requireInt(json, 'memberCount'),
      maxMembers: requireInt(json, 'maxMembers'),
      myRole: role == null ? null : CircleRole.fromWire(role),
      myAccessLevel: optionalInt(json, 'myAccessLevel') ?? 0,
      joinRequestStatus: optionalString(json, 'joinRequestStatus'),
      pendingRequestCount: optionalInt(json, 'pendingRequestCount') ?? 0,
      createdAt: requireDateTime(json, 'createdAt'),
      updatedAt: requireDateTime(json, 'updatedAt'),
    );
  }

  final String id;

  /// Only members receive the chat conversation id.
  final String? conversationId;
  final String name;
  final String description;
  final CircleVisibility visibility;
  final CircleJoinMode joinMode;
  final String ownerUserId;
  final int memberCount;
  final int maxMembers;
  final CircleRole? myRole;
  final int myAccessLevel;

  /// PENDING / REJECTED / APPROVED for non-members who applied, else null.
  final String? joinRequestStatus;
  final int pendingRequestCount;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isMember => myRole != null;
  bool get hasPendingRequest => joinRequestStatus == 'PENDING';
}

final class CircleJoinResult {
  const CircleJoinResult({required this.joined, required this.circle});

  factory CircleJoinResult.fromJson(JsonMap json) => CircleJoinResult(
    joined: requireString(json, 'status') == 'JOINED',
    circle: CircleView.fromJson(requireJsonMap(json['circle'], 'circle')),
  );

  final bool joined;
  final CircleView circle;
}

final class CircleMember {
  const CircleMember({
    required this.user,
    required this.role,
    required this.joinedAt,
    this.accessLevel,
  });

  factory CircleMember.fromJson(JsonMap json) => CircleMember(
    user: PublicUser.fromJson(requireJsonMap(json['user'], 'user')),
    role: CircleRole.fromWire(requireString(json, 'role')),
    accessLevel: optionalInt(json, 'accessLevel'),
    joinedAt: requireDateTime(json, 'joinedAt'),
  );

  final PublicUser user;
  final CircleRole role;
  final int? accessLevel;
  final DateTime joinedAt;
}

final class CircleJoinRequestView {
  const CircleJoinRequestView({
    required this.id,
    required this.user,
    required this.message,
    required this.createdAt,
  });

  factory CircleJoinRequestView.fromJson(JsonMap json) => CircleJoinRequestView(
    id: requireString(json, 'id'),
    user: PublicUser.fromJson(requireJsonMap(json['user'], 'user')),
    message: requireString(json, 'message'),
    createdAt: requireDateTime(json, 'createdAt'),
  );

  final String id;
  final PublicUser user;
  final String message;
  final DateTime createdAt;
}

final class CirclePost {
  const CirclePost({
    required this.id,
    required this.circleId,
    required this.author,
    required this.body,
    required this.commentCount,
    required this.createdAt,
    this.accessLevel,
    this.secureMessage,
  });

  factory CirclePost.fromJson(JsonMap json) => CirclePost(
    id: requireString(json, 'id'),
    circleId: requireString(json, 'circleId'),
    author: PublicUser.fromJson(requireJsonMap(json['author'], 'author')),
    body: optionalString(json, 'body') ?? '',
    accessLevel: optionalInt(json, 'accessLevel'),
    secureMessage: json['secureMessage'] == null
        ? null
        : MessageView.fromJson(
            requireJsonMap(json['secureMessage'], 'secureMessage'),
          ),
    commentCount: requireInt(json, 'commentCount'),
    createdAt: requireDateTime(json, 'createdAt'),
  );

  final String id;
  final String circleId;
  final PublicUser author;
  final String body;
  final int? accessLevel;
  final MessageView? secureMessage;
  bool get encrypted => (accessLevel ?? 0) > 0;
  final int commentCount;
  final DateTime createdAt;
}

final class CircleComment {
  const CircleComment({
    required this.id,
    required this.postId,
    required this.author,
    required this.body,
    required this.createdAt,
  });

  factory CircleComment.fromJson(JsonMap json) => CircleComment(
    id: requireString(json, 'id'),
    postId: requireString(json, 'postId'),
    author: PublicUser.fromJson(requireJsonMap(json['author'], 'author')),
    body: requireString(json, 'body'),
    createdAt: requireDateTime(json, 'createdAt'),
  );

  final String id;
  final String postId;
  final PublicUser author;
  final String body;
  final DateTime createdAt;
}

final class CursorPage<T> {
  const CursorPage({required this.items, required this.nextCursor});

  factory CursorPage.fromJson(JsonMap json, T Function(JsonMap json) parse) =>
      CursorPage<T>(
        items: parseObjectList<T>(json['items'], parse, 'items'),
        nextCursor: optionalString(json, 'nextCursor'),
      );

  final List<T> items;
  final String? nextCursor;
}
