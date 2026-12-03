import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

const int _maxTrackBytes = 80 * 1024 * 1024;
const int _keepFiles = 30;

bool get downloadRemoteBeforePlay => Platform.isAndroid;

Future<String> downloadToCache(http.Client client, String url, String key) async {
  final Directory directory =
      Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}music');
  await directory.create(recursive: true);
  final String name = key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  final File file = File('${directory.path}${Platform.pathSeparator}$name');
  if (await file.exists() && await file.length() > 0) {
    // Touch it so pruning keeps recently played tracks.
    await file.setLastModified(DateTime.now());
    return file.path;
  }
  final http.StreamedResponse response = await client
      .send(http.Request('GET', Uri.parse(url)))
      .timeout(const Duration(seconds: 30));
  if (response.statusCode != 200) {
    throw StateError('下载失败（HTTP ${response.statusCode}）');
  }
  final File partial = File('${file.path}.part');
  final IOSink sink = partial.openWrite();
  int total = 0;
  try {
    await for (final List<int> chunk
        in response.stream.timeout(const Duration(seconds: 30))) {
      total += chunk.length;
      if (total > _maxTrackBytes) {
        throw StateError('文件超过 ${_maxTrackBytes ~/ (1024 * 1024)} MB');
      }
      sink.add(chunk);
    }
    await sink.close();
  } on Object {
    await sink.close();
    if (await partial.exists()) {
      await partial.delete();
    }
    rethrow;
  }
  if (total == 0) {
    await partial.delete();
    throw StateError('下载内容为空');
  }
  await partial.rename(file.path);
  unawaited(_prune(directory));
  return file.path;
}

Future<void> _prune(Directory directory) async {
  try {
    final List<File> files = await directory
        .list()
        .where((FileSystemEntity entity) => entity is File && !entity.path.endsWith('.part'))
        .cast<File>()
        .toList();
    if (files.length <= _keepFiles) {
      return;
    }
    final List<(File, DateTime)> dated = <(File, DateTime)>[
      for (final File file in files) (file, await file.lastModified()),
    ]..sort(((File, DateTime) a, (File, DateTime) b) => a.$2.compareTo(b.$2));
    for (final (File file, DateTime _) in dated.take(files.length - _keepFiles)) {
      await file.delete();
    }
  } on Object {
    // The cache is best effort.
  }
}
