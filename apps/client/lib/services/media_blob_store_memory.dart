import 'dart:typed_data';

import 'media_blob_store.dart';

MediaBlobStore createStore(String accountKey) => _MemoryMediaBlobStore();

final class _MemoryMediaBlobStore implements MediaBlobStore {
  final Map<String, Uint8List> _items = <String, Uint8List>{};

  @override
  bool get persistent => false;

  @override
  Future<void> write(String id, Uint8List bytes) async {
    checkMediaId(id);
    _items[id] = Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List?> read(String id) async {
    checkMediaId(id);
    return _items[id];
  }

  @override
  Future<void> delete(String id) async {
    checkMediaId(id);
    _items.remove(id);
  }
}
