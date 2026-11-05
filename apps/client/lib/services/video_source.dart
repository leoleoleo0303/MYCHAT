import 'dart:typed_data';

import 'package:video_player/video_player.dart';

import 'video_source_stub.dart'
    if (dart.library.io) 'video_source_io.dart'
    if (dart.library.js_interop) 'video_source_web.dart' as platform;

/// A playable controller over decrypted bytes plus the cleanup that removes
/// the temporary plaintext (temp file on mobile, Blob URL on the web).
final class VideoHandle {
  VideoHandle(this.controller, this._release);

  final VideoPlayerController controller;
  final Future<void> Function() _release;

  Future<void> dispose() async {
    await controller.dispose();
    await _release();
  }
}

/// video_player has no Windows/Linux implementation; those platforms save
/// the decrypted file and open it in the system player instead.
bool get inlineVideoSupported => platform.inlineVideoSupported;

Future<VideoHandle> openVideo(Uint8List bytes, String mimeType) =>
    platform.openVideo(bytes, mimeType);
