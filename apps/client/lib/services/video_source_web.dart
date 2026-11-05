import 'dart:js_interop';
import 'dart:typed_data';

import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

import 'video_source.dart';

bool get inlineVideoSupported => true;

Future<VideoHandle> openVideo(Uint8List bytes, String mimeType) async {
  final web.Blob blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mimeType),
  );
  final String url = web.URL.createObjectURL(blob);
  final VideoPlayerController controller =
      VideoPlayerController.networkUrl(Uri.parse(url));
  return VideoHandle(controller, () async => web.URL.revokeObjectURL(url));
}
