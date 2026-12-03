import 'legacy_data_migration_stub.dart'
    if (dart.library.io) 'legacy_data_migration_io.dart' as platform;

/// Copies data from the pre-rename location when the new one is empty.
/// Never throws; a failed copy leaves the old data where it was.
Future<void> migrateLegacyAppData() => platform.migrateLegacyAppData();
