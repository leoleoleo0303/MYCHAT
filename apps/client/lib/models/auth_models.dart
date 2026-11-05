import 'dart:convert';
import 'dart:typed_data';

import 'json_helpers.dart';

final class UserProfile {
  const UserProfile({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarVersion,
    this.createdAt,
  });

  factory UserProfile.fromJson(JsonMap json) => UserProfile(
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

  JsonMap toJson() => <String, dynamic>{
        'id': id,
        'username': username,
        'displayName': displayName,
        'avatarVersion': avatarVersion,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };
}

final class AuthDevice {
  const AuthDevice({
    required this.id,
    required this.name,
    required this.platform,
  });

  factory AuthDevice.fromJson(JsonMap json) => AuthDevice(
        id: requireString(json, 'id'),
        name: requireString(json, 'name'),
        platform: requireString(json, 'platform'),
      );

  final String id;
  final String name;
  final String platform;

  JsonMap toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'platform': platform,
      };
}

final class AuthResult {
  const AuthResult({
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiresIn,
    required this.user,
    required this.device,
  });

  factory AuthResult.fromJson(JsonMap json) => AuthResult(
        accessToken: requireString(json, 'accessToken'),
        refreshToken: requireString(json, 'refreshToken'),
        accessTokenExpiresIn: requireInt(json, 'accessTokenExpiresIn'),
        user: UserProfile.fromJson(requireJsonMap(json['user'], 'user')),
        device: AuthDevice.fromJson(requireJsonMap(json['device'], 'device')),
      );

  final String accessToken;
  final String refreshToken;
  final int accessTokenExpiresIn;
  final UserProfile user;
  final AuthDevice device;
}

final class SessionData {
  const SessionData({
    required this.username,
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiresAt,
    required this.user,
    required this.device,
  });

  factory SessionData.fromAuth(String username, AuthResult result) => SessionData(
        username: username,
        accessToken: result.accessToken,
        refreshToken: result.refreshToken,
        accessTokenExpiresAt: DateTime.now().add(
          Duration(seconds: result.accessTokenExpiresIn),
        ),
        user: result.user,
        device: result.device,
      );

  final String username;
  final String accessToken;
  final String refreshToken;
  final DateTime accessTokenExpiresAt;
  final UserProfile user;
  final AuthDevice device;

  SessionData copyWith({
    String? username,
    String? accessToken,
    String? refreshToken,
    DateTime? accessTokenExpiresAt,
    UserProfile? user,
    AuthDevice? device,
  }) =>
      SessionData(
        username: username ?? this.username,
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        accessTokenExpiresAt:
            accessTokenExpiresAt ?? this.accessTokenExpiresAt,
        user: user ?? this.user,
        device: device ?? this.device,
      );
}

final class DeviceIdentity {
  DeviceIdentity({
    required this.username,
    required Uint8List encryptionPrivateKey,
    required Uint8List encryptionPublicKey,
    required Uint8List signingPrivateKey,
    required Uint8List signingPublicKey,
  })  : encryptionPrivateKey = Uint8List.fromList(encryptionPrivateKey),
        encryptionPublicKey = Uint8List.fromList(encryptionPublicKey),
        signingPrivateKey = Uint8List.fromList(signingPrivateKey),
        signingPublicKey = Uint8List.fromList(signingPublicKey);

  final String username;
  final Uint8List encryptionPrivateKey;
  final Uint8List encryptionPublicKey;
  final Uint8List signingPrivateKey;
  final Uint8List signingPublicKey;

  String get encryptionPublicKeyBase64 => base64Encode(encryptionPublicKey);
  String get signingPublicKeyBase64 => base64Encode(signingPublicKey);
}
