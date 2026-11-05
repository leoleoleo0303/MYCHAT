import 'dart:typed_data';

import 'video_source.dart';

bool get inlineVideoSupported => false;

Future<VideoHandle> openVideo(Uint8List bytes, String mimeType) =>
    throw UnsupportedError('当前平台不支持内嵌播放视频');
