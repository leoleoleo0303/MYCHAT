import 'dart:typed_data';

import 'media_blob_store_memory.dart'
    if (dart.library.io) 'media_blob_store_io.dart' as platform;

/// Stores media-library bytes for one account. Native platforms persist files
/// in the app support directory; the web keeps them only for this session.
abstract interface class MediaBlobStore {
  bool get persistent;
  Future<void> write(String id, Uint8List bytes);
  Future<Uint8List?> read(String id);
  Future<void> delete(String id);
}

final RegExp _safeSegment = RegExp(r'^[a-z0-9_-]{1,64}$');

MediaBlobStore createMediaBlobStore(String accountKey) {
  if (!_safeSegment.hasMatch(accountKey)) {
    throw ArgumentError.value(accountKey, 'accountKey', '无效的账户目录名');
  }
  return platform.createStore(accountKey);
}

void checkMediaId(String id) {
  if (!_safeSegment.hasMatch(id)) {
    throw ArgumentError.value(id, 'id', '无效的素材 ID');
  }
}
