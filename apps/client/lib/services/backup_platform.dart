import 'backup_archive.dart';
import 'backup_platform_web.dart'
    if (dart.library.io) 'backup_platform_io.dart' as platform;

/// A backup file chosen for restore (or found at the automatic location).
final class BackupFile {
  const BackupFile({required this.label, required this.open});

  /// File name or location, for display.
  final String label;

  /// Opens a fresh reader positioned at the start of the file.
  final Future<ByteSource> Function() open;
}

/// A backup being written. On native platforms it is a temp file that is
/// copied to its destination by [BackupPlatform.publish]/[BackupPlatform.export].
abstract interface class BackupBuffer implements ByteSink {
  Future<void> discard();
}

/// Where backups live on each platform.
///   Android  Download/MYChat/ (shared storage; survives uninstalling the app)
///   iOS      the app's Documents folder (visible in the Files app)
///   desktop  Documents/MYChat/
///   web      no automatic file; export downloads it, restore uploads it
abstract interface class BackupPlatform {
  bool get supportsAutoBackup;

  /// Folder of automatic backups, for display.
  String get autoBackupFolder;

  Future<BackupBuffer> createBuffer();

  /// Stores [buffer] as the automatic backup [fileName]; returns its location.
  Future<String> publish(BackupBuffer buffer, String fileName);

  /// Lets the user keep a copy (save dialog, or Download/MYChat on Android).
  /// Returns the location, or null if the user cancelled.
  Future<String?> export(BackupBuffer buffer, String fileName);

  /// The automatic backup [fileName] when this install can still read it.
  Future<BackupFile?> findAutomatic(String fileName);

  /// Opens the system file picker. Null if cancelled.
  Future<BackupFile?> pick();
}

BackupPlatform createBackupPlatform() => platform.create();

String automaticBackupName(String username) =>
    'MYChat-$username.$backupFileExtension';

String fullBackupName(String username, DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  final DateTime local = at.toLocal();
  return 'MYChat-$username-full-${local.year}${two(local.month)}${two(local.day)}'
      '-${two(local.hour)}${two(local.minute)}.$backupFileExtension';
}
