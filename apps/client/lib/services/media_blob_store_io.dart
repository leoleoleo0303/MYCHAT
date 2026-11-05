import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'media_blob_store.dart';

MediaBlobStore createStore(String accountKey) => _FileMediaBlobStore(accountKey);

final class _FileMediaBlobStore implements MediaBlobStore {
  _FileMediaBlobStore(this._accountKey);

  final String _accountKey;
  Directory? _directory;

  @override
  bool get persistent => true;

  Future<Directory> _root() async {
    final Directory? cached = _directory;
    if (cached != null) {
      return cached;
    }
    final Directory support = await getApplicationSupportDirectory();
    final Directory directory = Directory(
      '${support.path}${Platform.pathSeparator}media_library'
      '${Platform.pathSeparator}$_accountKey',
    );
    await directory.create(recursive: true);
    _directory = directory;
    return directory;
  }

  Future<File> _file(String id) async {
    checkMediaId(id);
    final Directory root = await _root();
    return File('${root.path}${Platform.pathSeparator}$id.bin');
  }

  @override
  Future<void> write(String id, Uint8List bytes) async {
    final File file = await _file(id);
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<Uint8List?> read(String id) async {
    final File file = await _file(id);
    if (!await file.exists()) {
      return null;
    }
    return file.readAsBytes();
  }

  @override
  Future<void> delete(String id) async {
    final File file = await _file(id);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
