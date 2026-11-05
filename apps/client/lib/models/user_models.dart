import 'json_helpers.dart';

final class PublicUser {
  const PublicUser({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarVersion,
    this.createdAt,
  });

  factory PublicUser.fromJson(JsonMap json) => PublicUser(
        id: requireString(json, 'id'),
        username: requireString(json, 'username'),
        displayName: requireString(json, 'displayName'),
        avatarVersion: optionalInt(json, 'avatarVersion'),
        createdAt: optionalDateTime(json, 'createdAt'),
      );

  final String id;
  final String username;
  final String displayName;
  final int? avatarVersion;
  final DateTime? createdAt;
}

final class OwnDevice {
  const OwnDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.encryptionPublicKey,
    required this.signingPublicKey,
    required this.lastSeenAt,
    required this.revokedAt,
    required this.createdAt,
    required this.current,
  });

  factory OwnDevice.fromJson(JsonMap json) => OwnDevice(
        id: requireString(json, 'id'),
        name: requireString(json, 'name'),
        platform: requireString(json, 'platform'),
        encryptionPublicKey: requireString(json, 'encryptionPublicKey'),
        signingPublicKey: requireString(json, 'signingPublicKey'),
        lastSeenAt: optionalDateTime(json, 'lastSeenAt'),
        revokedAt: optionalDateTime(json, 'revokedAt'),
        createdAt: requireDateTime(json, 'createdAt'),
        current: requireBool(json, 'current'),
      );

  final String id;
  final String name;
  final String platform;
  final String encryptionPublicKey;
  final String signingPublicKey;
  final DateTime? lastSeenAt;
  final DateTime? revokedAt;
  final DateTime createdAt;
  final bool current;
}

final class DeviceBundle {
  const DeviceBundle({
    required this.id,
    required this.userId,
    required this.name,
    required this.platform,
    required this.encryptionPublicKey,
    required this.signingPublicKey,
    required this.createdAt,
  });

  factory DeviceBundle.fromJson(JsonMap json) => DeviceBundle(
        id: requireString(json, 'id'),
        userId: requireString(json, 'userId'),
        name: requireString(json, 'name'),
        platform: requireString(json, 'platform'),
        encryptionPublicKey: requireString(json, 'encryptionPublicKey'),
        signingPublicKey: requireString(json, 'signingPublicKey'),
        createdAt: requireDateTime(json, 'createdAt'),
      );

  final String id;
  final String userId;
  final String name;
  final String platform;
  final String encryptionPublicKey;
  final String signingPublicKey;
  final DateTime createdAt;
}
