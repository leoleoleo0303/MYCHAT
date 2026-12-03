import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'backup_archive.dart';
import 'backup_platform.dart';

BackupPlatform create() => _WebBackupPlatform();

final class _MemoryBuffer implements BackupBuffer {
  final MemoryByteSink _sink = MemoryByteSink();

  Uint8List takeBytes() => _sink.takeBytes();

  @override
  Future<void> add(List<int> bytes) => _sink.add(bytes);

  @override
  Future<void> close() => _sink.close();

  @override
  Future<void> discard() async {
    _sink.takeBytes();
  }
}

final class _WebBackupPlatform implements BackupPlatform {
  @override
  bool get supportsAutoBackup => false;

  @override
  String get autoBackupFolder => '浏览器下载目录';

  @override
  Future<BackupBuffer> createBuffer() async => _MemoryBuffer();

  @override
  Future<String> publish(BackupBuffer buffer, String fileName) =>
      throw UnsupportedError('网页版不写入自动备份');

  @override
  Future<String?> export(BackupBuffer buffer, String fileName) async {
    await FilePicker.saveFile(
      dialogTitle: '导出 MYChat 备份',
      fileName: fileName,
      bytes: (buffer as _MemoryBuffer).takeBytes(),
    );
    return fileName;
  }

  @override
  Future<BackupFile?> findAutomatic(String fileName) async => null;

  @override
  Future<BackupFile?> pick() async {
    final FilePickerResult? result = await FilePicker.pickFiles(
      dialogTitle: '选择 MYChat 备份文件',
      withData: true,
    );
    final PlatformFile? file = result?.files.singleOrNull;
    final bytes = file?.bytes;
    if (file == null || bytes == null) {
      return null;
    }
    return BackupFile(
      label: file.name,
      open: () async => MemoryByteSource(bytes),
    );
  }
}
