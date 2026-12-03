import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Windows keeps app data in %APPDATA%\<CompanyName>\<ProductName>, taken
/// from the exe's version resource. The rename from MyWechat to MYChat
/// moved it, which would orphan the session, device keys, settings and
/// media library. Copy (not move) once, so an older build still works.
///
/// Android, iOS, Linux and macOS key their data by application ID, which
/// did not change.
Future<void> migrateLegacyAppData() async {
  if (!Platform.isWindows) {
    return;
  }
  try {
    final String? appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) {
      return;
    }
    final Directory current = await getApplicationSupportDirectory();
    final Directory legacy = Directory(
      '$appData${Platform.pathSeparator}MyWechat${Platform.pathSeparator}MyWechat',
    );
    if (current.path.toLowerCase() == legacy.path.toLowerCase() ||
        !await legacy.exists()) {
      return;
    }
    const String marker = 'flutter_secure_storage.dat';
    if (await File('${current.path}${Platform.pathSeparator}$marker').exists() ||
        !await File('${legacy.path}${Platform.pathSeparator}$marker').exists()) {
      return;
    }
    await _copyTree(legacy, current);
  } on Object {
    // Start with empty data rather than not at all.
  }
}

Future<void> _copyTree(Directory from, Directory to) async {
  await to.create(recursive: true);
  await for (final FileSystemEntity entity in from.list(followLinks: false)) {
    final String name = entity.uri.pathSegments.lastWhere((String s) => s.isNotEmpty);
    final String target = '${to.path}${Platform.pathSeparator}$name';
    if (entity is Directory) {
      await _copyTree(entity, Directory(target));
    } else if (entity is File && !await File(target).exists()) {
      await entity.copy(target);
    }
  }
}
