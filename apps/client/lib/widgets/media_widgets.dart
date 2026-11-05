import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../models/message_models.dart';
import '../services/message_service.dart';
import '../services/video_source.dart';
import 'common_widgets.dart';

/// Images up to this size load automatically; larger ones wait for a tap.
const int _autoLoadImageBytes = 8 * 1024 * 1024;

typedef SaveDecrypted = Future<void> Function(
  FileMessagePayload payload,
  Uint8List bytes,
);

/// Downloads, verifies and decrypts an image message, then shows it inline.
final class EncryptedImageView extends StatefulWidget {
  const EncryptedImageView({
    required this.messages,
    required this.payload,
    required this.onSave,
    super.key,
  });

  final MessageService messages;
  final FileMessagePayload payload;
  final SaveDecrypted onSave;

  @override
  State<EncryptedImageView> createState() => _EncryptedImageViewState();
}

final class _EncryptedImageViewState extends State<EncryptedImageView> {
  Future<Uint8List>? _bytes;

  @override
  void initState() {
    super.initState();
    if (widget.payload.plainSize <= _autoLoadImageBytes) {
      _bytes = widget.messages.fetchDecryptedFile(widget.payload);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Future<Uint8List>? bytes = _bytes;
    if (bytes == null) {
      return OutlinedButton.icon(
        onPressed: () => setState(
          () => _bytes = widget.messages.fetchDecryptedFile(widget.payload),
        ),
        icon: const Icon(Icons.image_outlined),
        label: Text('加载图片（${fileSizeLabel(widget.payload.plainSize)}）'),
      );
    }
    return FutureBuilder<Uint8List>(
      future: bytes,
      builder: (BuildContext context, AsyncSnapshot<Uint8List> snapshot) {
        if (snapshot.hasError) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.broken_image_outlined),
              const SizedBox(width: 6),
              const Flexible(child: Text('图片校验或解密失败')),
              TextButton(
                onPressed: () => setState(
                  () => _bytes =
                      widget.messages.fetchDecryptedFile(widget.payload),
                ),
                child: const Text('重试'),
              ),
            ],
          );
        }
        final Uint8List? data = snapshot.data;
        if (data == null) {
          return const SizedBox(
            width: 180,
            height: 120,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        return GestureDetector(
          onTap: () => showImageViewer(
            context,
            bytes: data,
            title: widget.payload.name,
            onSave: () => widget.onSave(widget.payload, data),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320, maxHeight: 260),
              child: Image.memory(
                data,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                errorBuilder: (BuildContext context, Object error,
                        StackTrace? stackTrace) =>
                    const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('无法显示此图片格式'),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> showImageViewer(
  BuildContext context, {
  required Uint8List bytes,
  required String title,
  Future<void> Function()? onSave,
}) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (BuildContext context) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(title, overflow: TextOverflow.ellipsis),
            actions: <Widget>[
              if (onSave != null)
                IconButton(
                  tooltip: '保存',
                  onPressed: onSave,
                  icon: const Icon(Icons.download),
                ),
            ],
          ),
          body: InteractiveViewer(
            maxScale: 6,
            child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
          ),
        ),
      ),
    );

/// A video message: decrypts on tap and plays inline where the platform
/// supports it (Android, iOS, macOS, Web); otherwise offers to save.
final class EncryptedVideoTile extends StatefulWidget {
  const EncryptedVideoTile({
    required this.messages,
    required this.payload,
    required this.onSave,
    super.key,
  });

  final MessageService messages;
  final FileMessagePayload payload;
  final SaveDecrypted onSave;

  @override
  State<EncryptedVideoTile> createState() => _EncryptedVideoTileState();
}

final class _EncryptedVideoTileState extends State<EncryptedVideoTile> {
  bool _loading = false;
  String? _error;

  Future<void> _open() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final Uint8List bytes =
          await widget.messages.fetchDecryptedFile(widget.payload);
      if (!mounted) {
        return;
      }
      if (inlineVideoSupported) {
        await showDialog<void>(
          context: context,
          builder: (BuildContext context) => VideoPlayerDialog(
            bytes: bytes,
            mimeType: widget.payload.mimeType,
            title: widget.payload.name,
            onSave: () => widget.onSave(widget.payload, bytes),
          ),
        );
      } else {
        await widget.onSave(widget.payload, bytes);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '视频校验或解密失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          InkWell(
            onTap: _loading ? null : _open,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 220,
              height: 124,
              decoration: BoxDecoration(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: _loading
                    ? const CircularProgressIndicator(color: Colors.white)
                    : const Icon(
                        Icons.play_circle_outline,
                        color: Colors.white,
                        size: 52,
                      ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${widget.payload.name} · ${fileSizeLabel(widget.payload.plainSize)}',
            style: Theme.of(context).textTheme.labelSmall,
            overflow: TextOverflow.ellipsis,
          ),
          if (!inlineVideoSupported)
            Text(
              '此平台点按后保存视频，用系统播放器打开',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      );
}

final class VideoPlayerDialog extends StatefulWidget {
  const VideoPlayerDialog({
    required this.bytes,
    required this.mimeType,
    required this.title,
    this.onSave,
    super.key,
  });

  final Uint8List bytes;
  final String mimeType;
  final String title;
  final Future<void> Function()? onSave;

  @override
  State<VideoPlayerDialog> createState() => _VideoPlayerDialogState();
}

final class _VideoPlayerDialogState extends State<VideoPlayerDialog> {
  VideoHandle? _handle;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    try {
      final VideoHandle handle = await openVideo(widget.bytes, widget.mimeType);
      if (!mounted) {
        await handle.dispose();
        return;
      }
      _handle = handle;
      await handle.controller.initialize();
      await handle.controller.play();
      handle.controller.addListener(_refresh);
      if (mounted) {
        setState(() {});
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '无法播放此视频：$error');
      }
    }
  }

  void _refresh() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    final VideoHandle? handle = _handle;
    if (handle != null) {
      handle.controller.removeListener(_refresh);
      unawaited(handle.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? controller = _handle?.controller;
    final bool ready = controller != null && controller.value.isInitialized;
    return AlertDialog(
      title: Text(widget.title, overflow: TextOverflow.ellipsis),
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      content: SizedBox(
        width: 480,
        child: _error != null
            ? Text(_error!)
            : !ready
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      AspectRatio(
                        aspectRatio: controller.value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                      VideoProgressIndicator(controller, allowScrubbing: true),
                    ],
                  ),
      ),
      actions: <Widget>[
        if (ready)
          IconButton(
            tooltip: controller.value.isPlaying ? '暂停' : '播放',
            onPressed: () => controller.value.isPlaying
                ? controller.pause()
                : controller.play(),
            icon: Icon(
              controller.value.isPlaying ? Icons.pause : Icons.play_arrow,
            ),
          ),
        if (widget.onSave != null)
          TextButton(onPressed: widget.onSave, child: const Text('保存')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
