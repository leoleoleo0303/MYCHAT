import 'json_helpers.dart';
import 'user_models.dart';

final class FriendRequest {
  const FriendRequest({
    required this.id,
    required this.status,
    required this.requester,
    required this.addressee,
    required this.createdAt,
    required this.respondedAt,
  });

  factory FriendRequest.fromJson(JsonMap json) => FriendRequest(
        id: requireString(json, 'id'),
        status: requireString(json, 'status'),
        requester: PublicUser.fromJson(
          requireJsonMap(json['requester'], 'requester'),
        ),
        addressee: PublicUser.fromJson(
          requireJsonMap(json['addressee'], 'addressee'),
        ),
        createdAt: requireDateTime(json, 'createdAt'),
        respondedAt: optionalDateTime(json, 'respondedAt'),
      );

  final String id;
  final String status;
  final PublicUser requester;
  final PublicUser addressee;
  final DateTime createdAt;
  final DateTime? respondedAt;
}

final class FriendEntry {
  const FriendEntry({
    required this.friendshipId,
    required this.user,
    required this.since,
    this.remark,
  });

  factory FriendEntry.fromJson(JsonMap json) => FriendEntry(
        friendshipId: requireString(json, 'friendshipId'),
        user: PublicUser.fromJson(requireJsonMap(json['user'], 'user')),
        since: optionalDateTime(json, 'since'),
        remark: optionalString(json, 'remark'),
      );

  final String friendshipId;
  final PublicUser user;
  final DateTime? since;
  final String? remark;

  String get displayName => remark ?? user.displayName;
}

final class CreatedFriendInvite {
  const CreatedFriendInvite({
    required this.id,
    required this.token,
    required this.qrPayload,
    required this.expiresAt,
    required this.singleUse,
  });

  factory CreatedFriendInvite.fromJson(JsonMap json) => CreatedFriendInvite(
        id: requireString(json, 'id'),
        token: requireString(json, 'token'),
        qrPayload: requireString(json, 'qrPayload'),
        expiresAt: requireDateTime(json, 'expiresAt'),
        singleUse: requireBool(json, 'singleUse'),
      );

  final String id;
  final String token;
  final String qrPayload;
  final DateTime expiresAt;
  final bool singleUse;
}

final class FriendInvite {
  const FriendInvite({
    required this.id,
    required this.expiresAt,
    required this.singleUse,
    required this.revokedAt,
    required this.consumedAt,
    required this.consumedByUserId,
    required this.createdAt,
  });

  factory FriendInvite.fromJson(JsonMap json) => FriendInvite(
        id: requireString(json, 'id'),
        expiresAt: requireDateTime(json, 'expiresAt'),
        singleUse: requireBool(json, 'singleUse'),
        revokedAt: optionalDateTime(json, 'revokedAt'),
        consumedAt: optionalDateTime(json, 'consumedAt'),
        consumedByUserId: optionalString(json, 'consumedByUserId'),
        createdAt: requireDateTime(json, 'createdAt'),
      );

  final String id;
  final DateTime expiresAt;
  final bool singleUse;
  final DateTime? revokedAt;
  final DateTime? consumedAt;
  final String? consumedByUserId;
  final DateTime createdAt;
}
