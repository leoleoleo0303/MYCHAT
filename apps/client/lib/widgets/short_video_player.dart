import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../config/app_config.dart';
import '../models/short_video_models.dart';
import '../services/api_client.dart';

final class ShortVideoPlayer extends StatefulWidget {
  const ShortVideoPlayer({
    required this.api,
    required this.video,
    required this.suspended,
    super.key,
  });

  final ApiClient api;
  final ShortVideoItem video;
  final bool suspended;

  @override
  State<ShortVideoPlayer> createState() => _ShortVideoPlayerState();
}

final class _ShortVideoPlayerState extends State<ShortVideoPlayer>
    with WidgetsBindingObserver {
  VideoPlayerController? _player;
  Object? _error;
  bool _foreground = true;
  bool _wantsPlay = true;
  bool _muted = kIsWeb;
  bool _opening = false;
  int _lastPosition = 0;
  int _watchedMs = 0;
  int _milestone = 0;

  @override
  void initState() {
    super.initState();
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    if (!AppConfig.isDesktop) unawaited(_start());
  }

  @override
  void didUpdateWidget(ShortVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.suspended != widget.suspended) unawaited(_syncPlaying());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    unawaited(_syncPlaying());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releasePlayer();
    super.dispose();
  }

  void _releasePlayer() {
    final VideoPlayerController? player = _player;
    if (player == null) return;
    _player = null;
    player.removeListener(_watch);
    unawaited(player.dispose());
  }

  Future<void> _start() async {
    _releasePlayer();
    _lastPosition = 0;
    setState(() => _error = null);
    try {
      final Uri url = await widget.api.shortVideoPlaybackUri(widget.video.id);
      if (!mounted) return;
      final VideoPlayerController player = VideoPlayerController.networkUrl(
        url,
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: false),
      );
      _player = player;
      await player.initialize().timeout(const Duration(seconds: 25));
      if (!mounted || _player != player) return;
      await player.setLooping(true);
      if (!mounted || _player != player) return;
      await player.setVolume(_muted ? 0 : 1);
      if (!mounted || _player != player) return;
      player.addListener(_watch);
      setState(() {});
      await _syncPlaying();
    } on Object {
      if (mounted) {
        _releasePlayer();
        setState(() => _error = '视频加载失败');
      }
    }
  }

  Future<void> _syncPlaying() async {
    final VideoPlayerController? player = _player;
    if (player == null || !player.value.isInitialized) return;
    try {
      if (_foreground && _wantsPlay && !widget.suspended) {
        await player.play();
      } else {
        await player.pause();
      }
    } on Object {
      if (!mounted || player != _player) return;
      setState(() => _wantsPlay = false);
    }
  }

  void _watch() {
    final VideoPlayerValue? value = _player?.value;
    if (value == null) return;
    final int position = value.position.inMilliseconds;
    final int difference = position - _lastPosition;
    _lastPosition = position;
    if (!_foreground ||
        !_wantsPlay ||
        widget.suspended ||
        !value.isPlaying ||
        value.isBuffering ||
        difference <= 0 ||
        difference > 1200) {
      return;
    }
    _watchedMs += difference;
    final int duration = widget.video.durationMs;
    if (_milestone < 1 && _watchedMs >= math.min(3000, duration ~/ 2)) {
      _milestone = 1;
      unawaited(_reportWatch(1));
    }
    if (_milestone < 2 && _watchedMs >= duration * 0.8) {
      _milestone = 2;
      unawaited(_reportWatch(2));
    }
  }

  Future<void> _reportWatch(int milestone) async {
    try {
      await widget.api.recordShortVideoWatch(widget.video.id, milestone);
    } on ApiException {
      // Playback continues if the server is temporarily unreachable.
    }
  }

  Future<void> _openDesktop() async {
    setState(() {
      _error = null;
      _opening = true;
    });
    try {
      final Uri url = await widget.api.shortVideoPlaybackUri(widget.video.id);
      if (!mounted) return;
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw StateError('No video handler');
      }
    } on Object {
      if (mounted) setState(() => _error = '无法打开视频');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _toggleVolume(VideoPlayerController player) async {
    try {
      await player.setVolume(_muted ? 1 : 0);
      if (mounted) setState(() => _muted = !_muted);
    } on Object {
      // The platform can reject a volume change while the player closes.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AppConfig.isDesktop) {
      return Center(
        child: FilledButton.tonalIcon(
          onPressed: _opening ? null : _openDesktop,
          icon: const Icon(Icons.open_in_new),
          label: Text(_error?.toString() ?? '打开视频'),
        ),
      );
    }
    final VideoPlayerController? player = _player;
    if (_error != null) return _retry();
    if (player == null || !player.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: player,
      child: RepaintBoundary(
        child: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.contain,
            child: SizedBox(
              width: player.value.size.width,
              height: player.value.size.height,
              child: VideoPlayer(player),
            ),
          ),
        ),
      ),
      builder: (context, value, child) {
        if (value.hasError) return _retry();
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            child!,
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                setState(() => _wantsPlay = !value.isPlaying);
                unawaited(_syncPlaying());
              },
              child: Center(
                child: value.isBuffering
                    ? const CircularProgressIndicator(color: Colors.white)
                    : value.isPlaying
                    ? null
                    : const Icon(
                        Icons.play_circle_fill,
                        color: Colors.white,
                        size: 66,
                        semanticLabel: '播放',
                      ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: IconButton.filledTonal(
                tooltip: _muted ? '取消静音' : '静音',
                onPressed: () => _toggleVolume(player),
                icon: Icon(_muted ? Icons.volume_off : Icons.volume_up),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: Colors.white,
                  backgroundColor: Colors.white24,
                  value: value.duration > Duration.zero
                      ? (value.position.inMilliseconds /
                                value.duration.inMilliseconds)
                            .clamp(0.0, 1.0)
                      : 0,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _retry() => Center(
    child: FilledButton.tonalIcon(
      onPressed: _start,
      icon: const Icon(Icons.refresh),
      label: const Text('重新播放'),
    ),
  );
}
