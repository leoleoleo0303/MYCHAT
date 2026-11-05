import 'dart:io';
import 'dart:typed_data';

import 'package:video_player/video_player.dart';

import 'video_source.dart';

bool get inlineVideoSupported =>
    Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

Future<VideoHandle> openVideo(Uint8List bytes, String mimeType) async {
  if (!inlineVideoSupported) {
    throw UnsupportedError('当前平台不支持内嵌播放视频');
  }
  // The player needs a file path. The decrypted copy lives in a private temp
  // directory only while the player is open and is deleted on dispose.
  final Directory directory =
      await Directory.systemTemp.createTemp('mywechat_video_');
  final String extension = switch (mimeType) {
    'video/webm' => 'webm',
    'video/quicktime' => 'mov',
    _ => 'mp4',
  };
  final File file = File('${directory.path}${Platform.pathSeparator}video.$extension');
  await file.writeAsBytes(bytes, flush: true);
  final VideoPlayerController controller = VideoPlayerController.file(file);
  return VideoHandle(controller, () async {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // Best effort: the OS clears its temp directory eventually.
    }
  });
}
