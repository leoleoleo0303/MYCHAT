import 'dart:convert';
import 'dart:typed_data';

import '../models/json_helpers.dart';
import 'vault_crypto.dart';

/// `.mychat` backup container, version 1.
///
///   "MYCHATBK"                      8 bytes
///   u32 headerLength, header JSON   plain: account, KDF, wrapped key
///   entries:  u16 pathLength, path, u32 dataLength, sealed data
///   u16 0                           end marker
///
/// Integers are big-endian. Each entry is XChaCha20-Poly1305 with the
/// account's local key; the associated data binds the archive ID and path.
/// The last entry, `manifest.json`, lists every other entry, so a reader can
/// tell a complete file from a truncated or spliced one.
const List<int> backupMagic = <int>[0x4D, 0x59, 0x43, 0x48, 0x41, 0x54, 0x42, 0x4B];
const String backupFileExtension = 'mychat';
const String manifestPath = 'manifest.json';
const int _maxHeaderBytes = 64 * 1024;
const int _maxEntryBytes = 512 * 1024 * 1024;

abstract interface class ByteSink {
  Future<void> add(List<int> bytes);
  Future<void> close();
}

abstract interface class ByteSource {
  /// Reads exactly [length] bytes or throws [FormatException] at EOF.
  Future<Uint8List> read(int length);
  Future<void> close();
}

final class MemoryByteSink implements ByteSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  Uint8List takeBytes() => _builder.takeBytes();

  @override
  Future<void> add(List<int> bytes) async => _builder.add(bytes);

  @override
  Future<void> close() async {}
}

final class MemoryByteSource implements ByteSource {
  MemoryByteSource(this._bytes);

  final Uint8List _bytes;
  int _offset = 0;

  @override
  Future<Uint8List> read(int length) async {
    if (length < 0 || _offset + length > _bytes.length) {
      throw const FormatException('备份文件不完整');
    }
    final Uint8List chunk = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return chunk;
  }

  @override
  Future<void> close() async {}
}

/// Plain header. Nothing here is secret; the account fields and KDF
/// parameters are bound into the wrapped key, so editing them breaks unlock.
final class BackupHeader {
  const BackupHeader({
    required this.archiveId,
    required this.createdAt,
    required this.username,
    required this.userId,
    required this.displayName,
    required this.kind,
    required this.kdf,
    required this.wrappedKey,
  });

  factory BackupHeader.fromJson(JsonMap json) {
    if (requireString(json, 'format') != 'mychat-backup' ||
        requireInt(json, 'version') != 1) {
      throw const FormatException('不是受支持的 MYChat 备份');
    }
    return BackupHeader(
      archiveId: requireString(json, 'archiveId'),
      createdAt: requireDateTime(json, 'createdAt'),
      username: requireString(json, 'username'),
      userId: requireString(json, 'userId'),
      displayName: requireString(json, 'displayName'),
      kind: requireString(json, 'kind'),
      kdf: KdfParams.fromJson(requireJsonMap(json['kdf'], 'kdf')),
      wrappedKey: base64Decode(requireString(json, 'wrappedKey')),
    );
  }

  final String archiveId;
  final DateTime createdAt;
  final String username;
  final String userId;
  final String displayName;

  /// `auto` (no attachments) or `full`.
  final String kind;
  final KdfParams kdf;
  final Uint8List wrappedKey;

  JsonMap toJson() => <String, dynamic>{
        'format': 'mychat-backup',
        'version': 1,
        'app': 'MYChat',
        'archiveId': archiveId,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'username': username,
        'userId': userId,
        'displayName': displayName,
        'kind': kind,
        'kdf': kdf.toJson(),
        'wrappedKey': base64Encode(wrappedKey),
      };

  static String wrapAssociatedData({
    required String username,
    required String userId,
    required KdfParams kdf,
  }) =>
      'mychat-backup-v1-wrap|$username|$userId|${kdf.canonical}';

  /// Unwraps the account key with [password]. Throws [VaultAuthException].
  Future<Uint8List> unlock(String password) async {
    final Uint8List kek = await VaultCrypto.deriveKek(password, kdf);
    final Uint8List key = await VaultCrypto.open(
      kek,
      wrappedKey,
      wrapAssociatedData(username: username, userId: userId, kdf: kdf),
    );
    if (key.length != VaultCrypto.keyLength) {
      throw const VaultAuthException();
    }
    return key;
  }
}

String _entryAssociatedData(String archiveId, String path) =>
    'mychat-backup-v1|$archiveId|$path';

final class BackupWriter {
  BackupWriter._(this._sink, this._header, this._key);

  final ByteSink _sink;
  final BackupHeader _header;
  final Uint8List _key;
  final List<JsonMap> _entries = <JsonMap>[];
  final Set<String> _paths = <String>{};
  bool _finished = false;

  static Future<BackupWriter> start(
    ByteSink sink,
    BackupHeader header,
    Uint8List key,
  ) async {
    final Uint8List headerBytes =
        Uint8List.fromList(utf8.encode(jsonEncode(header.toJson())));
    await sink.add(backupMagic);
    await sink.add(_u32(headerBytes.length));
    await sink.add(headerBytes);
    return BackupWriter._(sink, header, key);
  }

  Future<void> add(String path, List<int> plaintext) async {
    if (_finished || path == manifestPath || !_paths.add(path)) {
      throw StateError('重复或无效的备份条目：$path');
    }
    final Uint8List digest = await VaultCrypto.sha256(plaintext);
    await _write(path, plaintext);
    _entries.add(<String, dynamic>{
      'path': path,
      'size': plaintext.length,
      'sha256': base64Encode(digest),
    });
  }

  Future<void> addJson(String path, Object? value) =>
      add(path, utf8.encode(jsonEncode(value)));

  /// Writes the manifest and end marker, then closes the sink.
  Future<void> finish({JsonMap summary = const <String, dynamic>{}}) async {
    final JsonMap manifest = <String, dynamic>{
      'archiveId': _header.archiveId,
      'username': _header.username,
      'userId': _header.userId,
      'createdAt': _header.createdAt.toUtc().toIso8601String(),
      'summary': summary,
      'entries': _entries,
    };
    await _write(manifestPath, utf8.encode(jsonEncode(manifest)));
    await _sink.add(_u16(0));
    _finished = true;
    await _sink.close();
  }

  Future<void> _write(String path, List<int> plaintext) async {
    final Uint8List pathBytes = Uint8List.fromList(utf8.encode(path));
    if (pathBytes.isEmpty || pathBytes.length > 1024) {
      throw ArgumentError.value(path, 'path');
    }
    final Uint8List sealed = await VaultCrypto.seal(
      _key,
      plaintext,
      _entryAssociatedData(_header.archiveId, path),
    );
    await _sink.add(_u16(pathBytes.length));
    await _sink.add(pathBytes);
    await _sink.add(_u32(sealed.length));
    await _sink.add(sealed);
  }
}

final class BackupEntry {
  const BackupEntry(this.path, this.bytes);

  final String path;
  final Uint8List bytes;
}

final class BackupReader {
  BackupReader._(this._source, this.header);

  final ByteSource _source;
  final BackupHeader header;
  JsonMap _summary = const <String, dynamic>{};

  /// Counts written by the backup (available after [readAll]).
  JsonMap get summary => _summary;

  static Future<BackupReader> open(ByteSource source) async {
    final Uint8List magic = await source.read(backupMagic.length);
    for (int i = 0; i < backupMagic.length; i += 1) {
      if (magic[i] != backupMagic[i]) {
        throw const FormatException('这不是 MYChat 备份文件');
      }
    }
    final int headerLength = _readU32(await source.read(4));
    if (headerLength <= 0 || headerLength > _maxHeaderBytes) {
      throw const FormatException('备份头部损坏');
    }
    final Object? decoded = jsonDecode(utf8.decode(await source.read(headerLength)));
    return BackupReader._(source, BackupHeader.fromJson(requireJsonMap(decoded, '备份头部')));
  }

  /// Decrypts every entry with [key], checks them against the manifest, and
  /// only then returns them, so nothing is applied from a damaged file.
  ///
  /// Entries for which [streamIf] returns true (large attachments) go to
  /// [onStreamed] as soon as their own tag verifies, so they are not held
  /// in memory. They are still checked against the manifest, but a caller
  /// may already have stored some of them when a later check fails; use it
  /// only for data that is safe to keep on its own (a cache).
  Future<List<BackupEntry>> readAll(
    Uint8List key, {
    bool Function(String path)? streamIf,
    Future<void> Function(BackupEntry entry)? onStreamed,
  }) async {
    final List<BackupEntry> entries = <BackupEntry>[];
    final List<({String path, int size, String sha256})> seen =
        <({String path, int size, String sha256})>[];
    JsonMap? manifest;
    while (true) {
      final int pathLength = _readU16(await _source.read(2));
      if (pathLength == 0) {
        break;
      }
      if (manifest != null) {
        throw const FormatException('备份清单之后还有数据');
      }
      final String path = utf8.decode(await _source.read(pathLength));
      final int length = _readU32(await _source.read(4));
      if (length < VaultCrypto.overhead || length > _maxEntryBytes) {
        throw const FormatException('备份条目长度无效');
      }
      final Uint8List plain = await VaultCrypto.open(
        key,
        await _source.read(length),
        _entryAssociatedData(header.archiveId, path),
      );
      if (path == manifestPath) {
        manifest = requireJsonMap(jsonDecode(utf8.decode(plain)), '备份清单');
        continue;
      }
      seen.add((
        path: path,
        size: plain.length,
        sha256: base64Encode(await VaultCrypto.sha256(plain)),
      ));
      final BackupEntry entry = BackupEntry(path, plain);
      if (streamIf != null && onStreamed != null && streamIf(path)) {
        await onStreamed(entry);
      } else {
        entries.add(entry);
      }
    }
    await _source.close();
    if (manifest == null) {
      throw const FormatException('备份文件不完整（缺少清单）');
    }
    if (manifest['archiveId'] != header.archiveId ||
        manifest['username'] != header.username ||
        manifest['userId'] != header.userId) {
      throw const FormatException('备份清单与文件头不一致');
    }
    final List<Object?> listed = requireJsonList(manifest['entries'], 'entries');
    if (listed.length != seen.length) {
      throw const FormatException('备份文件不完整（条目数量不符）');
    }
    for (int i = 0; i < seen.length; i += 1) {
      final JsonMap item = requireJsonMap(listed[i], 'entry');
      if (item['path'] != seen[i].path ||
          item['size'] != seen[i].size ||
          item['sha256'] != seen[i].sha256) {
        throw FormatException('备份条目校验失败：${seen[i].path}');
      }
    }
    _summary = manifest['summary'] is Map<String, dynamic>
        ? manifest['summary'] as JsonMap
        : const <String, dynamic>{};
    return entries;
  }

  Future<void> close() => _source.close();
}

Uint8List _u16(int value) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, value);

Uint8List _u32(int value) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, value);

int _readU16(Uint8List bytes) =>
    ByteData.sublistView(bytes).getUint16(0);

int _readU32(Uint8List bytes) =>
    ByteData.sublistView(bytes).getUint32(0);
