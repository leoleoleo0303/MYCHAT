import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'vault_files.dart';

VaultFiles openStore(String accountKey) => _DiskVaultFiles(accountKey);

/// `<app support>/vault/<account>/…`. App-private on Android and iOS; on
/// desktop it is the per-user application data folder.
final class _DiskVaultFiles implements VaultFiles {
  _DiskVaultFiles(this._accountKey);

  final String _accountKey;
  Directory? _root;
  String? _location;

  @override
  bool get persistent => true;

  @override
  String? get location => _location;

  Future<Directory> _directory() async {
    final Directory? cached = _root;
    if (cached != null) {
      return cached;
    }
    final Directory support = await getApplicationSupportDirectory();
    final Directory root = Directory(
      '${support.path}${Platform.pathSeparator}vault'
      '${Platform.pathSeparator}$_accountKey',
    );
    await root.create(recursive: true);
    _location = root.path;
    return _root = root;
  }

  Future<File> _file(String path) async {
    checkVaultPath(path);
    final Directory root = await _directory();
    return File(
      '${root.path}${Platform.pathSeparator}'
      '${path.replaceAll('/', Platform.pathSeparator)}',
    );
  }

  @override
  Future<Uint8List?> read(String path) async {
    final File file = await _file(path);
    try {
      return await file.readAsBytes();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final File file = await _file(path);
    await file.parent.create(recursive: true);
    final File temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> delete(String path) async {
    final File file = await _file(path);
    try {
      await file.delete();
    } on PathNotFoundException {
      // Already gone.
    }
  }

  @override
  Future<void> deletePrefix(String prefix) async {
    checkVaultPrefix(prefix);
    for (final VaultFileInfo info in await list(prefix)) {
      await delete(info.path);
    }
  }

  @override
  Future<List<VaultFileInfo>> list(String prefix) async {
    checkVaultPrefix(prefix);
    final Directory root = await _directory();
    final Directory start = prefix.isEmpty
        ? root
        : Directory(
            '${root.path}${Platform.pathSeparator}'
            '${prefix.substring(0, prefix.length - 1).replaceAll('/', Platform.pathSeparator)}',
          );
    if (!await start.exists()) {
      return const <VaultFileInfo>[];
    }
    final List<VaultFileInfo> result = <VaultFileInfo>[];
    final int rootLength = root.path.length + 1;
    await for (final FileSystemEntity entity
        in start.list(recursive: true, followLinks: false)) {
      if (entity is! File || entity.path.endsWith('.tmp')) {
        continue;
      }
      final String relative = entity.path
          .substring(rootLength)
          .replaceAll(Platform.pathSeparator, '/');
      final FileStat stat = await entity.stat();
      result.add(
        VaultFileInfo(path: relative, size: stat.size, modified: stat.modified),
      );
    }
    return result;
  }
}
