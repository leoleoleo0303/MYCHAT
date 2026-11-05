import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../models/realtime_models.dart';
import '../services/call_service.dart';
import '../services/realtime_service.dart';

final class CallScreen extends StatefulWidget {
  const CallScreen({
    required this.realtime,
    required this.callId,
    required this.conversationId,
    required this.targetUserId,
    required this.displayName,
    required this.mediaType,
    required this.incoming,
    this.initialOffer,
    this.initialSignals = const <CallSignal>[],
    super.key,
  });

  final RealtimeService realtime;
  final String callId;
  final String conversationId;
  final String targetUserId;
  final String displayName;
  final CallMediaType mediaType;
  final bool incoming;
  final CallSignal? initialOffer;
  final List<CallSignal> initialSignals;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

final class _CallScreenState extends State<CallScreen> {
  late final CallService _call;
  Timer? _closeTimer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _call = CallService(
      realtime: widget.realtime,
      callId: widget.callId,
      conversationId: widget.conversationId,
      targetUserId: widget.targetUserId,
      mediaType: widget.mediaType,
      incoming: widget.incoming,
      initialOffer: widget.initialOffer,
      initialSignals: widget.initialSignals,
    );
    _call.addListener(_handleCallChanged);
    unawaited(_call.start());
  }

  /// Closes the screen when the call ends for any reason other than the local
  /// hang-up button, which closes immediately on its own.
  void _handleCallChanged() {
    if (!_call.ended || _closing) {
      return;
    }
    _closing = true;
    // Leave the end reason (e.g. "对方已挂断") on screen briefly.
    final Duration delay = _call.error == null
        ? const Duration(milliseconds: 1200)
        : const Duration(milliseconds: 2500);
    _closeTimer = Timer(delay, _closeRoute);
  }

  Future<void> _hangUp() async {
    if (_closing) {
      return;
    }
    _closing = true;
    await _call.hangUp();
    _closeRoute();
  }

  void _closeRoute() {
    if (!mounted) {
      return;
    }
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    if (route == null) {
      return;
    }
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else if (route.isActive) {
      // Something (e.g. a dialog) was pushed on top; remove only this route.
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    _call.removeListener(_handleCallChanged);
    _call.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF111418),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          foregroundColor: Colors.white,
          title: Text(widget.displayName),
        ),
        body: AnimatedBuilder(
          animation: _call,
          builder: (BuildContext context, Widget? child) => SafeArea(
            top: false,
            child: Column(
              children: <Widget>[
                Expanded(
                  child: widget.mediaType == CallMediaType.video
                      ? _videoLayout()
                      : const Center(
                          child: CircleAvatar(
                            radius: 58,
                            backgroundColor: Color(0xFF28443A),
                            child: Icon(
                              Icons.call,
                              color: Colors.white,
                              size: 54,
                            ),
                          ),
                        ),
                ),
                Text(
                  _call.status,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
                if (_call.error != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      _call.error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Text(
                    '媒体由 WebRTC DTLS-SRTP 保护；复杂网络或对称 NAT 下需通过 dart-define 配置 TURN。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Wrap(
                    spacing: 18,
                    children: <Widget>[
                      _control(
                        tooltip: _call.microphoneMuted ? '打开麦克风' : '静音',
                        icon: _call.microphoneMuted ? Icons.mic_off : Icons.mic,
                        onPressed: _call.toggleMicrophone,
                      ),
                      if (_call.hasVideo)
                        _control(
                          tooltip: '切换摄像头',
                          icon: Icons.cameraswitch,
                          onPressed: _call.switchCamera,
                        ),
                      IconButton.filled(
                        tooltip: '挂断',
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(58, 58),
                        ),
                        onPressed: _call.ended ? null : _hangUp,
                        icon: const Icon(Icons.call_end),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _videoLayout() => Stack(
        fit: StackFit.expand,
        children: <Widget>[
          RTCVideoView(
            _call.remoteRenderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
          ),
          Positioned(
            right: 16,
            top: 16,
            width: 128,
            height: 180,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: RTCVideoView(
                _call.localRenderer,
                mirror: true,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              ),
            ),
          ),
        ],
      );

  Widget _control({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) =>
      IconButton.filledTonal(
        tooltip: tooltip,
        style: IconButton.styleFrom(
          minimumSize: const Size(54, 54),
          backgroundColor: Colors.white24,
          foregroundColor: Colors.white,
        ),
        onPressed: onPressed,
        icon: Icon(icon),
      );
}
