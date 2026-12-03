import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'backup_archive.dart';
import 'backup_platform.dart';
import 'vault_crypto.dart';

BackupPlatform create() => _NativeBackupPlatform();

/// Android side lives in MainActivity.kt.
const MethodChannel _channel = MethodChannel('mychat/backup');

final class _FileBuffer implements BackupBuffer {
  _FileBuffer(this.file, this._handle);

  final File file;
  final RandomAccessFile _handle;
  bool _closed = false;

  @override
  Future<void> add(List<int> bytes) async {
    await _handle.writeFrom(bytes);
  }

  @override
  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      await _handle.flush();
      await _handle.close();
    }
  }

  @override
  Future<void> discard() async {
    await close();
    try {
      await file.delete();
    } on PathNotFoundException {
      // Already moved or removed.
    }
  }
}

final class _FileSource implements ByteSource {
  _FileSource(this._handle);

  final RandomAccessFile _handle;
  bool _closed = false;

  @override
  Future<Uint8List> read(int length) async {
    final Uint8List bytes = await _handle.read(length);
    if (bytes.length != length) {
      throw const FormatException('备份文件不完整');
    }
    return bytes;
  }

  @override
  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      await _handle.close();
    }
  }
}

BackupFile _fileBackup(String path, String label) => BackupFile(
      label: label,
      open: () async => _FileSource(await File(path).open()),
    );

final class _NativeBackupPlatform implements BackupPlatform {
  bool get _android => Platform.isAndroid;
  bool get _ios => Platform.isIOS;

  @override
  bool get supportsAutoBackup => true;

  @override
  String get autoBackupFolder {
    if (_android) return '下载/MYChat（Download/MYChat）';
    if (_ios) return '“文件”App › 我的 iPhone › MYChat';
    return '文档/MYChat（Documents/MYChat）';
  }

  /// Desktop: Documents/MYChat. iOS: the app's Documents folder.
  Future<Directory> _folder() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    final Directory folder = _ios
        ? documents
        : Directory('${documents.path}${Platform.pathSeparator}MYChat');
    await folder.create(recursive: true);
    return folder;
  }

  @override
  Future<BackupBuffer> createBuffer() async {
    final Directory temp = await getTemporaryDirectory();
    final String suffix = VaultCrypto.randomBytes(6)
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final File file = File(
      '${temp.path}${Platform.pathSeparator}mychat-backup-$suffix.part',
    );
    return _FileBuffer(file, await file.open(mode: FileMode.writeOnly));
  }

  @override
  Future<String> publish(BackupBuffer buffer, String fileName) async {
    final _FileBuffer source = buffer as _FileBuffer;
    await source.close();
    try {
      if (_android) {
        final String? location = await _channel.invokeMethod<String>(
          'publish',
          <String, String>{'source': source.file.path, 'name': fileName},
        );
        return location ?? 'Download/MYChat/$fileName';
      }
      final Directory folder = await _folder();
      final String target = '${folder.path}${Platform.pathSeparator}$fileName';
      // Copy then rename so a crash never leaves a half-written backup in
      // place of the previous good one.
      final File staged = await source.file.copy('$target.part');
      await staged.rename(target);
      return target;
    } finally {
      await source.discard();
    }
  }

  @override
  Future<String?> export(BackupBuffer buffer, String fileName) async {
    final _FileBuffer source = buffer as _FileBuffer;
    await source.close();
    try {
      if (_android) {
        return await _channel.invokeMethod<String>(
          'publish',
          <String, String>{'source': source.file.path, 'name': fileName},
        );
      }
      if (_ios) {
        final String? saved = await FilePicker.saveFile(
          dialogTitle: '导出 MYChat 备份',
          fileName: fileName,
          bytes: await source.file.readAsBytes(),
        );
        return saved;
      }
      final String? path = await FilePicker.saveFile(
        dialogTitle: '导出 MYChat 完整备份',
        fileName: fileName,
        initialDirectory: (await _folder()).path,
      );
      if (path == null) {
        return null;
      }
      await source.file.copy(path);
      return path;
    } finally {
      await source.discard();
    }
  }

  @override
  Future<BackupFile?> findAutomatic(String fileName) async {
    if (_android) {
      // Readable only while this install owns the file; after a reinstall
      // Android hides it and the user picks it instead.
      final String? path = await _channel.invokeMethod<String>(
        'find',
        <String, String>{'name': fileName},
      );
      return path == null ? null : _fileBackup(path, 'Download/MYChat/$fileName');
    }
    final File file =
        File('${(await _folder()).path}${Platform.pathSeparator}$fileName');
    return await file.exists() ? _fileBackup(file.path, file.path) : null;
  }

  @override
  Future<BackupFile?> pick() async {
    final FilePickerResult? result = await FilePicker.pickFiles(
      dialogTitle: '选择 MYChat 备份文件（.mychat）',
      initialDirectory: _android || _ios ? null : (await _folder()).path,
    );
    final PlatformFile? file = result?.files.singleOrNull;
    final String? path = file?.path;
    if (file == null || path == null) {
      return null;
    }
    return _fileBackup(path, file.name);
  }
}
