import 'dart:typed_data';

import 'vault_files_memory.dart'
    if (dart.library.io) 'vault_files_io.dart' as platform;

/// One stored vault file.
final class VaultFileInfo {
  const VaultFileInfo({
    required this.path,
    required this.size,
    required this.modified,
  });

  final String path;
  final int size;
  final DateTime modified;
}

/// Opaque byte storage for one account's local vault. Paths are relative
/// and use `/`. Callers encrypt before writing; this layer never sees
/// plaintext.
abstract interface class VaultFiles {
  /// False on the web, where data lasts only for this page session.
  bool get persistent;

  /// Where the files live, for display. Null on the web.
  String? get location;

  Future<Uint8List?> read(String path);

  /// Replaces the file atomically (temp file + rename on native platforms).
  Future<void> write(String path, Uint8List bytes);

  Future<void> delete(String path);

  /// Deletes every file whose path starts with [prefix] (for example
  /// `messages/<conversationId>/`).
  Future<void> deletePrefix(String prefix);

  /// Files under [prefix], in no particular order.
  Future<List<VaultFileInfo>> list(String prefix);
}

final RegExp _accountPattern = RegExp(r'^[a-z0-9_]{3,32}$');
final RegExp _segmentPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

VaultFiles openVaultFiles(String accountKey) {
  if (!_accountPattern.hasMatch(accountKey)) {
    throw ArgumentError.value(accountKey, 'accountKey', '无效的账户目录名');
  }
  return platform.openStore(accountKey);
}

/// Accepts `a/b/c.ext` made of safe segments only; rejects `..`, absolute
/// paths, backslashes, and empty segments.
void checkVaultPath(String path) {
  final List<String> segments = path.split('/');
  if (segments.isEmpty ||
      segments.length > 4 ||
      segments.any((String s) => !_segmentPattern.hasMatch(s) || s.contains('..'))) {
    throw ArgumentError.value(path, 'path', '无效的本地存储路径');
  }
}

/// Prefixes end with `/` (or are empty for "everything").
void checkVaultPrefix(String prefix) {
  if (prefix.isEmpty) {
    return;
  }
  if (!prefix.endsWith('/')) {
    throw ArgumentError.value(prefix, 'prefix', '前缀必须以 / 结尾');
  }
  checkVaultPath(prefix.substring(0, prefix.length - 1));
}
