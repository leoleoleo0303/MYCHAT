import 'dart:typed_data';

import 'api_client.dart';

final class AvatarRepository {
  AvatarRepository({required ApiClient api}) : _api = api;

  final ApiClient _api;
  final Map<_AvatarCacheKey, Future<Uint8List?>> _cache =
      <_AvatarCacheKey, Future<Uint8List?>>{};

  Future<Uint8List?> getAvatar({
    required String userId,
    required int? avatarVersion,
  }) {
    final _AvatarCacheKey key = _AvatarCacheKey(userId, avatarVersion);
    return _cache.putIfAbsent(
      key,
      () => avatarVersion == null
          ? Future<Uint8List?>.value(null)
          : _loadAvatar(key),
    );
  }

  Future<Uint8List?> _loadAvatar(_AvatarCacheKey key) async {
    try {
      return await _api.getAvatarBytes(key.userId);
    } on Object {
      _cache.remove(key);
      rethrow;
    }
  }

  void invalidate(String userId) {
    _cache.removeWhere(
      (_AvatarCacheKey key, Future<Uint8List?> _) => key.userId == userId,
    );
  }

  void clear() {
    _cache.clear();
  }
}

final class _AvatarCacheKey {
  const _AvatarCacheKey(this.userId, this.avatarVersion);

  final String userId;
  final int? avatarVersion;

  @override
  bool operator ==(Object other) =>
      other is _AvatarCacheKey &&
      other.userId == userId &&
      other.avatarVersion == avatarVersion;

  @override
  int get hashCode => Object.hash(userId, avatarVersion);
}
