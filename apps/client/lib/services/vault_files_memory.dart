import 'dart:typed_data';

import 'vault_files.dart';

// Survives logout/login inside one page session, like the rest of the web
// client's in-memory state.
final Map<String, MemoryVaultFiles> _stores = <String, MemoryVaultFiles>{};

VaultFiles openStore(String accountKey) =>
    _stores.putIfAbsent(accountKey, MemoryVaultFiles.new);

/// In-memory store for the web and for tests.
final class MemoryVaultFiles implements VaultFiles {
  final Map<String, ({Uint8List bytes, DateTime modified})> _files =
      <String, ({Uint8List bytes, DateTime modified})>{};

  @override
  bool get persistent => false;

  @override
  String? get location => null;

  @override
  Future<Uint8List?> read(String path) async {
    checkVaultPath(path);
    return _files[path]?.bytes;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    checkVaultPath(path);
    _files[path] = (bytes: Uint8List.fromList(bytes), modified: DateTime.now());
  }

  @override
  Future<void> delete(String path) async {
    checkVaultPath(path);
    _files.remove(path);
  }

  @override
  Future<void> deletePrefix(String prefix) async {
    checkVaultPrefix(prefix);
    _files.removeWhere((String key, _) => key.startsWith(prefix));
  }

  @override
  Future<List<VaultFileInfo>> list(String prefix) async {
    checkVaultPrefix(prefix);
    return <VaultFileInfo>[
      for (final MapEntry<String, ({Uint8List bytes, DateTime modified})> entry
          in _files.entries)
        if (entry.key.startsWith(prefix))
          VaultFileInfo(
            path: entry.key,
            size: entry.value.bytes.length,
            modified: entry.value.modified,
          ),
    ];
  }
}
