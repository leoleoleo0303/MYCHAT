import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import '../models/auth_models.dart';
import '../models/circle_models.dart';
import '../models/conversation_models.dart';
import '../models/friend_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/short_video_models.dart';
import '../models/user_models.dart';
import 'secure_storage_service.dart';
import 'short_video_upload.dart';

typedef SessionChanged = void Function(SessionData? session);

final class ApiException implements Exception {
  const ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  /// The member device set changed between fetching devices and sending
  /// (a device was added/revoked or someone joined/left a circle).
  bool get isEnvelopeRace =>
      statusCode == 400 &&
      message.contains('Envelopes must cover every active device');

  @override
  String toString() {
    final String prefix = switch (statusCode) {
      0 => '网络请求失败',
      400 => '请求内容有误',
      401 => '登录已失效',
      403 => '没有操作权限',
      404 => '内容不存在',
      409 => '操作发生冲突',
      >= 500 => '服务器暂时不可用',
      _ => '请求失败（$statusCode）',
    };
    return '$prefix：$message';
  }
}

final class ApiClient {
  ApiClient({
    required SecureStorageService storage,
    http.Client? httpClient,
    this.onSessionChanged,
  })  : _storage = storage,
        _http = httpClient ?? http.Client();

  final SecureStorageService _storage;
  final http.Client _http;
  final SessionChanged? onSessionChanged;
  SessionData? _session;
  Future<bool>? _refreshInFlight;

  SessionData? get session => _session;

  void useSession(SessionData? value) {
    _session = value;
  }

  Future<AuthResult> register({
    required String username,
    required String displayName,
    required String password,
    required String deviceName,
    required String platform,
    required DeviceIdentity identity,
  }) async {
    final String normalized = SecureStorageService.normalizeUsername(username);
    final Object? value = await _request(
      'POST',
      '/auth/register',
      authenticated: false,
      body: <String, dynamic>{
        'username': normalized,
        'displayName': displayName.trim(),
        'password': password,
        'deviceName': deviceName.trim(),
        'platform': platform,
        'encryptionPublicKey': identity.encryptionPublicKeyBase64,
        'signingPublicKey': identity.signingPublicKeyBase64,
      },
    );
    return _adoptAuth(normalized, value);
  }

  Future<AuthResult> login({
    required String username,
    required String password,
    required String deviceName,
    required String platform,
    required DeviceIdentity identity,
  }) async {
    final String normalized = SecureStorageService.normalizeUsername(username);
    final Object? value = await _request(
      'POST',
      '/auth/login',
      authenticated: false,
      body: <String, dynamic>{
        'username': normalized,
        'password': password,
        'deviceName': deviceName.trim(),
        'platform': platform,
        'encryptionPublicKey': identity.encryptionPublicKeyBase64,
        'signingPublicKey': identity.signingPublicKeyBase64,
      },
    );
    return _adoptAuth(normalized, value);
  }

  Future<void> logout() async {
    await _request('POST', '/auth/logout');
  }

  /// True when [password] is the signed-in user's password (server answers
  /// 204, or 403 for a wrong password).
  Future<bool> verifyPassword(String password) async {
    try {
      await _request(
        'POST',
        '/auth/verify-password',
        body: <String, dynamic>{'password': password},
      );
      return true;
    } on ApiException catch (error) {
      if (error.statusCode == 403) {
        return false;
      }
      rethrow;
    }
  }

  Future<UserProfile> getMe() async {
    final Object? value = await _request('GET', '/users/me');
    return UserProfile.fromJson(requireJsonMap(value));
  }

  Future<void> adoptCurrentUser(UserProfile user) async {
    final SessionData? current = _session;
    if (current == null) {
      throw StateError('尚未登录，无法更新当前用户');
    }
    if (user.id != current.user.id) {
      throw ArgumentError.value(user.id, 'user.id', '不是当前用户');
    }
    final SessionData next = current.copyWith(user: user);
    await _storage.saveSession(next);
    _session = next;
    onSessionChanged?.call(next);
  }

  Future<List<PublicUser>> searchUsers(String query) async {
    final Object? value = await _request(
      'GET',
      '/users/search',
      query: <String, String>{'q': query.trim()},
    );
    return parseObjectList<PublicUser>(value, PublicUser.fromJson);
  }

  Future<List<OwnDevice>> getOwnDevices() async {
    final Object? value = await _request('GET', '/users/me/devices');
    return parseObjectList<OwnDevice>(value, OwnDevice.fromJson);
  }

  Future<List<DeviceBundle>> getConversationDevices(
    String conversationId,
  ) async {
    final Object? value = await _request(
      'GET',
      '/users/conversations/$conversationId/devices',
    );
    return parseObjectList<DeviceBundle>(value, DeviceBundle.fromJson);
  }

  Future<void> revokeDevice(String deviceId) async {
    await _request('DELETE', '/users/me/devices/$deviceId');
  }

  Future<FriendRequest> sendFriendRequest(String addresseeId) async {
    final Object? value = await _request(
      'POST',
      '/friends/requests',
      body: <String, dynamic>{'addresseeId': addresseeId},
    );
    return FriendRequest.fromJson(requireJsonMap(value));
  }

  Future<List<FriendRequest>> getFriendInbox() async {
    final Object? value = await _request('GET', '/friends/requests/inbox');
    return parseObjectList<FriendRequest>(value, FriendRequest.fromJson);
  }

  Future<List<FriendRequest>> getFriendOutbox() async {
    final Object? value = await _request('GET', '/friends/requests/outbox');
    return parseObjectList<FriendRequest>(value, FriendRequest.fromJson);
  }

  Future<FriendRequest> acceptFriendRequest(String requestId) async {
    final Object? value =
        await _request('PATCH', '/friends/requests/$requestId/accept');
    return FriendRequest.fromJson(requireJsonMap(value));
  }

  Future<FriendRequest> rejectFriendRequest(String requestId) async {
    final Object? value =
        await _request('PATCH', '/friends/requests/$requestId/reject');
    return FriendRequest.fromJson(requireJsonMap(value));
  }

  Future<CreatedFriendInvite> createFriendInvite({
    int expiresInSeconds = 300,
    bool singleUse = true,
  }) async {
    final Object? value = await _request(
      'POST',
      '/friends/invites',
      body: <String, dynamic>{
        'expiresInSeconds': expiresInSeconds,
        'singleUse': singleUse,
      },
    );
    return CreatedFriendInvite.fromJson(requireJsonMap(value));
  }

  Future<List<FriendInvite>> getFriendInvites() async {
    final Object? value = await _request('GET', '/friends/invites');
    return parseObjectList<FriendInvite>(value, FriendInvite.fromJson);
  }

  Future<FriendEntry> redeemFriendInvite(String token) async {
    final Object? value = await _request(
      'POST',
      '/friends/invites/redeem',
      body: <String, dynamic>{'token': token},
    );
    return FriendEntry.fromJson(requireJsonMap(value));
  }

  Future<void> revokeFriendInvite(String inviteId) async {
    await _request('DELETE', '/friends/invites/$inviteId');
  }

  Future<List<FriendEntry>> getFriends() async {
    final Object? value = await _request('GET', '/friends');
    return parseObjectList<FriendEntry>(value, FriendEntry.fromJson);
  }

  Future<FriendEntry> setFriendRemark(
    String friendUserId,
    String remark,
  ) async {
    final Object? value = await _request(
      'PUT',
      '/friends/$friendUserId/remark',
      body: <String, dynamic>{'remark': remark.trim()},
    );
    return FriendEntry.fromJson(requireJsonMap(value));
  }

  Future<void> removeFriendRemark(String friendUserId) async {
    await _request('DELETE', '/friends/$friendUserId/remark');
  }

  Future<void> removeFriend(String friendUserId) async {
    await _request('DELETE', '/friends/$friendUserId');
  }

  Future<ConversationView> createDirectConversation(String friendUserId) async {
    final Object? value = await _request(
      'POST',
      '/conversations/direct',
      body: <String, dynamic>{'friendUserId': friendUserId},
    );
    return ConversationView.fromJson(requireJsonMap(value));
  }

  Future<List<ConversationView>> getConversations() async {
    final Object? value = await _request('GET', '/conversations');
    return parseObjectList<ConversationView>(value, ConversationView.fromJson);
  }

  // ------------------------------------------------------------------ circles

  Future<CircleView> createCircle({
    required String name,
    required String description,
    required CircleVisibility visibility,
    required CircleJoinMode joinMode,
  }) async {
    final Object? value = await _request(
      'POST',
      '/circles',
      body: <String, dynamic>{
        'name': name.trim(),
        'description': description.trim(),
        'visibility': visibility.wireValue,
        'joinMode': joinMode.wireValue,
      },
    );
    return CircleView.fromJson(requireJsonMap(value));
  }

  Future<List<CircleView>> searchCircles(String query) async {
    final String trimmed = query.trim();
    final Object? value = await _request(
      'GET',
      '/circles/search',
      query: <String, String>{if (trimmed.isNotEmpty) 'q': trimmed},
    );
    return parseObjectList<CircleView>(value, CircleView.fromJson);
  }

  Future<List<CircleView>> getMyCircles() async {
    final Object? value = await _request('GET', '/circles/mine');
    return parseObjectList<CircleView>(value, CircleView.fromJson);
  }

  Future<CircleView> getCircle(String circleId) async {
    final Object? value = await _request('GET', '/circles/$circleId');
    return CircleView.fromJson(requireJsonMap(value));
  }

  Future<CircleView> updateCircle(
    String circleId, {
    String? name,
    String? description,
    CircleVisibility? visibility,
    CircleJoinMode? joinMode,
  }) async {
    final Object? value = await _request(
      'PATCH',
      '/circles/$circleId',
      body: <String, dynamic>{
        if (name != null) 'name': name.trim(),
        if (description != null) 'description': description.trim(),
        if (visibility != null) 'visibility': visibility.wireValue,
        if (joinMode != null) 'joinMode': joinMode.wireValue,
      },
    );
    return CircleView.fromJson(requireJsonMap(value));
  }

  Future<void> dissolveCircle(String circleId) async {
    await _request('DELETE', '/circles/$circleId');
  }

  Future<CircleJoinResult> joinCircle(String circleId, {String? message}) async {
    final Object? value = await _request(
      'POST',
      '/circles/$circleId/join',
      body: <String, dynamic>{
        if (message != null && message.trim().isNotEmpty)
          'message': message.trim(),
      },
    );
    return CircleJoinResult.fromJson(requireJsonMap(value));
  }

  Future<void> leaveCircle(String circleId) async {
    await _request('POST', '/circles/$circleId/leave');
  }

  Future<List<CircleMember>> getCircleMembers(String circleId) async {
    final Object? value = await _request('GET', '/circles/$circleId/members');
    return parseObjectList<CircleMember>(value, CircleMember.fromJson);
  }

  Future<void> addCircleMember(String circleId, String userId) async {
    await _request(
      'POST',
      '/circles/$circleId/members',
      body: <String, dynamic>{'userId': userId},
    );
  }

  Future<void> removeCircleMember(String circleId, String userId) async {
    await _request('DELETE', '/circles/$circleId/members/$userId');
  }

  Future<void> setCircleMemberRole(
    String circleId,
    String userId,
    CircleRole role,
  ) async {
    await _request(
      'PATCH',
      '/circles/$circleId/members/$userId',
      body: <String, dynamic>{'role': role.wireValue},
    );
  }

  Future<List<CircleJoinRequestView>> getCircleJoinRequests(
    String circleId,
  ) async {
    final Object? value = await _request('GET', '/circles/$circleId/requests');
    return parseObjectList<CircleJoinRequestView>(
      value,
      CircleJoinRequestView.fromJson,
    );
  }

  Future<void> respondCircleJoinRequest(
    String circleId,
    String requestId, {
    required bool approve,
  }) async {
    await _request(
      'POST',
      '/circles/$circleId/requests/$requestId',
      body: <String, dynamic>{'approve': approve},
    );
  }

  Future<CursorPage<CirclePost>> getCirclePosts(
    String circleId, {
    String? cursor,
    int limit = 20,
    int level = 0,
  }) async {
    final Object? value = await _request(
      'GET',
      '/circles/$circleId/posts',
      query: <String, String>{
        'limit': '$limit',
        'level': '$level',
        if (cursor != null) 'cursor': cursor,
      },
    );
    return CursorPage<CirclePost>.fromJson(
      requireJsonMap(value),
      CirclePost.fromJson,
    );
  }

  Future<CirclePost> createCirclePost(
    String circleId,
    String body, {
    bool makePublic = false,
  }) async {
    final Object? value = await _request(
      'POST',
      '/circles/$circleId/posts',
      body: <String, dynamic>{'body': body.trim(), if (makePublic) 'level': 0},
    );
    return CirclePost.fromJson(requireJsonMap(value));
  }

  Future<List<DeviceBundle>> getCirclePostDevices(String circleId, int level) async {
    final Object? value = await _request(
      'GET', '/circles/$circleId/post-devices',
      query: <String, String>{'level': '$level'},
    );
    return parseObjectList<DeviceBundle>(value, DeviceBundle.fromJson);
  }

  Future<void> sendEncryptedCirclePost(String circleId, int level, SendMessageRequest message) async {
    await _request(
      'POST', '/circles/$circleId/encrypted-posts',
      body: <String, dynamic>{
        'id': message.clientMessageId,
        'level': level,
        'encryptedPayload': message.encryptedPayload,
        'signature': message.signature,
        'envelopes': message.envelopes.map((envelope) => envelope.toJson()).toList(),
      },
    );
  }

  Future<void> setCircleMemberAccessLevel(String circleId, String userId, int level) async {
    await _request(
      'PATCH', '/circles/$circleId/members/$userId/access-level',
      body: <String, dynamic>{'level': level},
    );
  }

  Future<void> deleteCirclePost(String circleId, String postId) async {
    await _request('DELETE', '/circles/$circleId/posts/$postId');
  }

  Future<CursorPage<CircleComment>> getCircleComments(
    String circleId,
    String postId, {
    String? cursor,
    int limit = 50,
  }) async {
    final Object? value = await _request(
      'GET',
      '/circles/$circleId/posts/$postId/comments',
      query: <String, String>{
        'limit': '$limit',
        if (cursor != null) 'cursor': cursor,
      },
    );
    return CursorPage<CircleComment>.fromJson(
      requireJsonMap(value),
      CircleComment.fromJson,
    );
  }

  Future<CircleComment> createCircleComment(
    String circleId,
    String postId,
    String body,
  ) async {
    final Object? value = await _request(
      'POST',
      '/circles/$circleId/posts/$postId/comments',
      body: <String, dynamic>{'body': body.trim()},
    );
    return CircleComment.fromJson(requireJsonMap(value));
  }

  Future<void> deleteCircleComment(
    String circleId,
    String postId,
    String commentId,
  ) async {
    await _request(
      'DELETE',
      '/circles/$circleId/posts/$postId/comments/$commentId',
    );
  }

  // ----------------------------------------------------------------- messages

  Future<MessageView> sendMessage(SendMessageRequest request) async {
    final Object? value = await _request(
      'POST',
      '/messages',
      body: request.toJson(),
    );
    return MessageView.fromJson(requireJsonMap(value));
  }

  Future<RecallResult> recallMessage(String messageId) async {
    final Object? value = await _request('POST', '/messages/$messageId/recall');
    return RecallResult.fromJson(requireJsonMap(value));
  }

  /// Replaces the ciphertext of an own TEXT message (same clientMessageId).
  Future<MessageView> editMessage(String messageId, SendMessageRequest request) async {
    final JsonMap full = request.toJson();
    final Object? value = await _request(
      'PUT',
      '/messages/$messageId',
      body: <String, dynamic>{
        'encryptedPayload': full['encryptedPayload'],
        'signature': full['signature'],
        'protocolVersion': full['protocolVersion'],
        'envelopes': full['envelopes'],
      },
    );
    return MessageView.fromJson(requireJsonMap(value));
  }

  /// [forEveryone] erases an own message for all members; otherwise the
  /// message is hidden on all of the caller's devices only.
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {
    await _request(
      'DELETE',
      '/messages/$messageId',
      query: <String, String>{'scope': forEveryone ? 'all' : 'me'},
    );
  }

  /// Hides the whole history of [conversationId] for the caller.
  Future<void> clearConversation(String conversationId) async {
    await _request(
      'POST',
      '/messages/clear',
      body: <String, dynamic>{'conversationId': conversationId},
    );
  }

  Future<MessagePage> getMessages({
    required String conversationId,
    String? cursor,
    int limit = 50,
  }) async {
    final Object? value = await _request(
      'GET',
      '/messages',
      query: <String, String>{
        'conversationId': conversationId,
        'limit': '$limit',
        if (cursor != null) 'cursor': cursor,
      },
    );
    return MessagePage.fromJson(requireJsonMap(value));
  }

  Future<MessageReceiptUpdateResult> updateMessageReceipts({
    required String conversationId,
    required List<String> messageIds,
    required MessageReceiptStatus status,
  }) async {
    if (messageIds.isEmpty || messageIds.length > 100) {
      throw RangeError.range(messageIds.length, 1, 100, 'messageIds.length');
    }
    if (status == MessageReceiptStatus.sent) {
      throw ArgumentError.value(status, 'status', '只能更新为 DELIVERED 或 READ');
    }
    final Object? value = await _request(
      'PATCH',
      '/messages/receipts',
      body: <String, dynamic>{
        'conversationId': conversationId,
        'messageIds': List<String>.of(messageIds, growable: false),
        'status': status.wireValue,
      },
    );
    return MessageReceiptUpdateResult.fromJson(requireJsonMap(value));
  }

  Future<UnreadSummary> getUnreadSummary() async {
    final Object? value = await _request('GET', '/messages/unread');
    return UnreadSummary.fromJson(requireJsonMap(value));
  }

  Future<UploadedFile> uploadCiphertext({
    required String conversationId,
    required Uint8List ciphertext,
  }) async {
    http.Response response = await _multipartOnce(
      method: 'POST',
      path: '/files',
      fieldName: 'ciphertext',
      bytes: ciphertext,
      fields: <String, String>{'conversationId': conversationId},
    );
    if (response.statusCode == 401 && await _refreshOnce()) {
      response = await _multipartOnce(
        method: 'POST',
        path: '/files',
        fieldName: 'ciphertext',
        bytes: ciphertext,
        fields: <String, String>{'conversationId': conversationId},
      );
    }
    final Object? value = _decodeResponse(response);
    return UploadedFile.fromJson(requireJsonMap(value));
  }

  Future<Uint8List> downloadCiphertext(String fileId) async {
    http.Response response = await _downloadOnce(
      '/files/$fileId',
      accept: 'application/octet-stream',
    );
    if (response.statusCode == 401 && await _refreshOnce()) {
      response = await _downloadOnce(
        '/files/$fileId',
        accept: 'application/octet-stream',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _exceptionFromResponse(response);
    }
    return Uint8List.fromList(response.bodyBytes);
  }

  Future<int> uploadAvatar(Uint8List avatar) async {
    if (avatar.isEmpty) {
      throw const FormatException('头像不能为空');
    }
    if (avatar.length > AppConfig.maxAvatarBytes) {
      throw FormatException(
        '头像不能超过 ${AppConfig.maxAvatarBytes} bytes',
      );
    }
    final Uint8List uploadBytes = Uint8List.fromList(avatar);
    http.Response response = await _multipartOnce(
      method: 'PUT',
      path: '/users/me/avatar',
      fieldName: 'avatar',
      bytes: uploadBytes,
    );
    if (response.statusCode == 401 && await _refreshOnce()) {
      response = await _multipartOnce(
        method: 'PUT',
        path: '/users/me/avatar',
        fieldName: 'avatar',
        bytes: uploadBytes,
      );
    }
    final JsonMap json = requireJsonMap(_decodeResponse(response));
    final int avatarVersion = requireInt(json, 'avatarVersion');
    await _adoptAvatarVersion(avatarVersion);
    return avatarVersion;
  }

  Future<void> deleteAvatar() async {
    await _request('DELETE', '/users/me/avatar');
    await _adoptAvatarVersion(null);
  }

  Future<Uint8List?> getAvatarBytes(String userId) async {
    http.Response response = await _downloadOnce(
      '/users/$userId/avatar',
      accept: 'image/webp',
    );
    if (response.statusCode == 401 && await _refreshOnce()) {
      response = await _downloadOnce(
        '/users/$userId/avatar',
        accept: 'image/webp',
      );
    }
    if (response.statusCode == 404) {
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _exceptionFromResponse(response);
    }
    return Uint8List.fromList(response.bodyBytes);
  }

  Future<void> registerFcmToken(String token) async {
    final String normalized = token.trim();
    if (normalized.isEmpty) {
      throw const FormatException('FCM token 不能为空');
    }
    await _request(
      'PUT',
      '/push/fcm-token',
      body: <String, dynamic>{'token': normalized},
    );
  }

  Future<void> removeFcmToken() async {
    await _request('DELETE', '/push/fcm-token');
  }

  Future<bool> refreshSession() => _refreshOnce();

  Future<void> clearLocalSession() async {
    final String? username = _session?.username;
    _session = null;
    await _storage.clearSessionTokens(username);
    onSessionChanged?.call(null);
  }

  Future<AuthResult> _adoptAuth(String username, Object? value) async {
    final AuthResult result = AuthResult.fromJson(requireJsonMap(value));
    final SessionData next = SessionData.fromAuth(username, result);
    await _storage.saveSession(next);
    _session = next;
    onSessionChanged?.call(next);
    return result;
  }

  Future<void> _adoptAvatarVersion(int? avatarVersion) async {
    final SessionData? current = _session;
    if (current == null) {
      return;
    }
    final UserProfile previous = current.user;
    await adoptCurrentUser(
      UserProfile(
        id: previous.id,
        username: previous.username,
        displayName: previous.displayName,
        avatarVersion: avatarVersion,
        createdAt: previous.createdAt,
      ),
    );
  }

  Future<({List<ShortVideoItem> items, int? nextOffset, String snapshot})>
      getShortVideos({
    required ShortVideoFeedMode mode,
    String query = '',
    String keywords = '',
    int offset = 0,
    String? snapshot,
  }) async {
    final JsonMap json = requireJsonMap(await _request(
      'GET',
      '/short-videos',
      query: <String, String>{
        'mode': mode.name,
        'offset': '$offset',
        if (query.isNotEmpty) 'q': query,
        if (keywords.isNotEmpty) 'keywords': keywords,
        if (snapshot != null) 'snapshot': snapshot,
      },
    ));
    return (
      items: parseObjectList(json['items'], ShortVideoItem.fromJson),
      nextOffset: optionalInt(json, 'nextOffset'),
      snapshot: requireString(json, 'snapshot'),
    );
  }

  Future<Uri> shortVideoPlaybackUri(String id) async {
    final JsonMap json = requireJsonMap(await _request(
      'GET',
      '/short-videos/$id/playback',
    ));
    return _uri('/short-videos/$id/media', <String, String>{
      'token': requireString(json, 'token'),
    });
  }

  Future<void> uploadShortVideo({
    required String id,
    required ShortVideoUpload video,
    required String caption,
    required String tags,
    required void Function(double) onProgress,
  }) async {
    Future<http.Response> send() => video.send(
      client: _http,
      uri: _uri('/short-videos'),
      token: _requiredAccessToken(),
      fields: <String, String>{'id': id, 'caption': caption, 'tags': tags},
      onProgress: onProgress,
    );
    try {
      final SessionData? current = _session;
      if (current != null && current.accessTokenExpiresAt.difference(DateTime.now()) <
          const Duration(seconds: 30)) {
        await _refreshOnce();
      }
      http.Response response = await send();
      if (response.statusCode == 401 && await _refreshOnce()) {
        onProgress(0);
        response = await send();
      }
      _decodeResponse(response);
    } on ApiException {
      rethrow;
    } on Object catch (error) {
      throw ApiException(0, _networkMessage(error));
    }
  }

  Future<void> setShortVideoLike(String id, bool enabled) =>
      _setShortVideoToggle('/short-videos/$id/like', enabled);

  Future<void> setShortVideoSaved(String id, bool enabled) =>
      _setShortVideoToggle('/short-videos/$id/save', enabled);

  Future<void> setShortVideoFollow(String authorId, bool enabled) =>
      _setShortVideoToggle('/short-videos/authors/$authorId/follow', enabled);

  Future<void> _setShortVideoToggle(String path, bool enabled) async {
    await _request('PUT', path, body: <String, dynamic>{'enabled': enabled});
  }

  Future<void> recordShortVideoWatch(String id, int milestone) async {
    await _request(
      'PUT',
      '/short-videos/$id/watch',
      body: <String, dynamic>{'milestone': milestone},
    );
  }

  Future<({List<ShortVideoComment> items, int? nextOffset})>
      getShortVideoComments(String id, int offset) async {
    final JsonMap json = requireJsonMap(await _request(
      'GET',
      '/short-videos/$id/comments',
      query: <String, String>{'offset': '$offset'},
    ));
    return (
      items: parseObjectList(json['items'], ShortVideoComment.fromJson),
      nextOffset: optionalInt(json, 'nextOffset'),
    );
  }

  Future<ShortVideoComment> addShortVideoComment(String id, String body) async {
    return ShortVideoComment.fromJson(requireJsonMap(await _request(
      'POST',
      '/short-videos/$id/comments',
      body: <String, dynamic>{'body': body},
    )));
  }

  Future<Object?> _request(
    String method,
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    bool authenticated = true,
  }) async {
    http.Response response;
    try {
      response = await _jsonOnce(
        method,
        path,
        body: body,
        query: query,
        authenticated: authenticated,
      );
      if (authenticated && response.statusCode == 401 && await _refreshOnce()) {
        response = await _jsonOnce(
          method,
          path,
          body: body,
          query: query,
          authenticated: true,
        );
      }
    } on ApiException {
      rethrow;
    } on Object catch (error) {
      throw ApiException(0, _networkMessage(error));
    }
    return _decodeResponse(response);
  }

  Future<http.Response> _jsonOnce(
    String method,
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    required bool authenticated,
  }) {
    final Map<String, String> headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (authenticated) 'Authorization': 'Bearer ${_requiredAccessToken()}',
    };
    final Uri uri = _uri(path, query);
    final String? encodedBody = body == null ? null : jsonEncode(body);
    return switch (method) {
      'GET' => _http.get(uri, headers: headers),
      'POST' => _http.post(uri, headers: headers, body: encodedBody),
      'PUT' => _http.put(uri, headers: headers, body: encodedBody),
      'PATCH' => _http.patch(uri, headers: headers, body: encodedBody),
      'DELETE' => _http.delete(uri, headers: headers),
      _ => throw ArgumentError.value(method, 'method'),
    };
  }

  Future<http.Response> _multipartOnce({
    required String method,
    required String path,
    required String fieldName,
    required Uint8List bytes,
    Map<String, String> fields = const <String, String>{},
  }) async {
    try {
      final http.MultipartRequest request = http.MultipartRequest(
        method,
        _uri(path),
      )
        ..headers['Accept'] = 'application/json'
        ..headers['Authorization'] = 'Bearer ${_requiredAccessToken()}'
        ..fields.addAll(fields)
        // A filename is required: without it the part has no `filename=`
        // in Content-Disposition and multer treats it as a text field, so
        // the server never sees the file. The name itself is not used.
        ..files.add(
          http.MultipartFile.fromBytes(fieldName, bytes, filename: '$fieldName.bin'),
        );
      final http.StreamedResponse response = await _http.send(request);
      return http.Response.fromStream(response);
    } on ApiException {
      rethrow;
    } on Object catch (error) {
      throw ApiException(0, _networkMessage(error));
    }
  }

  Future<http.Response> _downloadOnce(
    String path, {
    required String accept,
  }) async {
    try {
      return await _http.get(
        _uri(path),
        headers: <String, String>{
          'Accept': accept,
          'Authorization': 'Bearer ${_requiredAccessToken()}',
        },
      );
    } on ApiException {
      rethrow;
    } on Object catch (error) {
      throw ApiException(0, _networkMessage(error));
    }
  }

  Future<bool> _refreshOnce() {
    final Future<bool>? running = _refreshInFlight;
    if (running != null) {
      return running;
    }
    late final Future<bool> pending;
    pending = _performRefresh().whenComplete(() {
      if (identical(_refreshInFlight, pending)) {
        _refreshInFlight = null;
      }
    });
    _refreshInFlight = pending;
    return pending;
  }

  Future<bool> _performRefresh() async {
    final SessionData? current = _session;
    if (current == null || current.refreshToken.isEmpty) {
      return false;
    }
    try {
      final http.Response response = await _jsonOnce(
        'POST',
        '/auth/refresh',
        body: <String, dynamic>{'refreshToken': current.refreshToken},
        authenticated: false,
      );
      final Object? value = _decodeResponse(response);
      final AuthResult result = AuthResult.fromJson(requireJsonMap(value));
      final SessionData next = SessionData.fromAuth(current.username, result);
      // This write stores the newly rotated refresh token before the in-memory
      // access token is replaced or realtime reconnects with it.
      await _storage.saveSession(next);
      _session = next;
      onSessionChanged?.call(next);
      return true;
    } on ApiException catch (error) {
      if (error.statusCode == 401) {
        await clearLocalSession();
      }
      rethrow;
    } on Object catch (error) {
      throw ApiException(0, _networkMessage(error));
    }
  }

  Object? _decodeResponse(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _exceptionFromResponse(response);
    }
    if (response.bodyBytes.isEmpty) {
      return null;
    }
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on Object catch (error) {
      throw ApiException(response.statusCode, '服务器返回了无效 JSON：$error');
    }
  }

  ApiException _exceptionFromResponse(http.Response response) {
    String message = response.reasonPhrase ?? '未知错误';
    if (response.bodyBytes.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is Map<Object?, Object?>) {
          final JsonMap json = requireJsonMap(decoded, '错误响应');
          final Object? raw = json['message'];
          if (raw is String && raw.isNotEmpty) {
            message = raw;
          } else if (raw is List<Object?>) {
            message = raw.whereType<String>().join('；');
          }
        }
      } on Object {
        // Preserve the HTTP status/reason when the error body is not JSON.
      }
    }
    return ApiException(response.statusCode, message);
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final Uri uri = Uri.parse('${AppConfig.apiBaseUrl}$path');
    return query == null || query.isEmpty
        ? uri
        : uri.replace(queryParameters: query);
  }

  String _requiredAccessToken() {
    final String? token = _session?.accessToken;
    if (token == null || token.isEmpty) {
      throw const ApiException(401, '本地没有可用登录会话');
    }
    return token;
  }

  static String _networkMessage(Object error) {
    if (error is TimeoutException) {
      return '连接超时';
    }
    if (error is http.ClientException) {
      return error.message;
    }
    return '无法连接服务器';
  }

  void dispose() {
    _http.close();
  }
}
