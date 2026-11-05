import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../config/app_config.dart';
import '../models/realtime_models.dart';
import 'realtime_service.dart';

/// Wire values for `call:end.reason`. Older clients may send other strings,
/// which are treated as a normal hang-up.
abstract final class CallEndReason {
  static const String hangup = 'hangup';
  static const String declined = 'declined';
  static const String busy = 'busy';
  static const String noAnswer = 'no-answer';
  static const String cancelled = 'cancelled';
  static const String setupFailed = 'setup-failed';
  static const String connectionFailed = 'connection-failed';
  static const String screenClosed = 'screen-closed';
}

final class CallService extends ChangeNotifier {
  CallService({
    required RealtimeService realtime,
    required this.callId,
    required this.conversationId,
    required this.targetUserId,
    required this.mediaType,
    required this.incoming,
    this.initialOffer,
    this.initialSignals = const <CallSignal>[],
  }) : _realtime = realtime;

  /// How long an outgoing call rings before it is cancelled as unanswered.
  static const Duration ringTimeout = Duration(seconds: 45);

  /// After an answer, media must connect within this window. Also covers a
  /// lost hang-up signal so the screen can never stay open forever.
  static const Duration connectTimeout = Duration(seconds: 30);

  static int _activeCalls = 0;

  /// True while any call screen holds media resources. Used to reply "busy".
  static bool get hasActiveCall => _activeCalls > 0;

  final RealtimeService _realtime;
  final String callId;
  final String conversationId;
  final String targetUserId;
  final CallMediaType mediaType;
  final bool incoming;
  final CallSignal? initialOffer;
  final List<CallSignal> initialSignals;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final List<RTCIceCandidate> _pendingCandidates = <RTCIceCandidate>[];
  StreamSubscription<RealtimeEvent>? _subscription;
  RTCPeerConnection? _peer;
  MediaStream? _localStream;
  Timer? _ringTimer;
  Timer? _connectTimer;
  bool _counted = false;
  bool _remoteDescriptionSet = false;
  bool _microphoneMuted = false;
  bool _ended = false;
  bool _endedByRemote = false;
  bool _released = false;
  bool _disposed = false;
  String _status = '正在准备安全媒体连接…';
  String? _error;

  bool get microphoneMuted => _microphoneMuted;
  bool get ended => _ended;
  bool get endedByRemote => _endedByRemote;
  String get status => _status;
  String? get error => _error;
  bool get hasVideo => mediaType == CallMediaType.video;

  Future<void> start() async {
    // Subscribe before the first await so a hang-up that arrives while the
    // camera is opening is never missed.
    _subscription = _realtime.events.listen(_handleEvent);
    _activeCalls += 1;
    _counted = true;

    final bool cancelledBeforeStart = initialSignals.any(
      (CallSignal signal) => signal.eventName == 'call:end',
    );
    if (cancelledBeforeStart) {
      await hangUp(reason: CallEndReason.cancelled, notifyRemote: false);
      return;
    }

    try {
      await Future.wait(<Future<void>>[
        localRenderer.initialize(),
        remoteRenderer.initialize(),
      ]);
      if (_ended) {
        return;
      }
      _peer = await createPeerConnection(
        <String, dynamic>{
          'iceServers': _iceServers(),
          'sdpSemantics': 'unified-plan',
        },
        <String, dynamic>{},
      );
      if (_ended) {
        await _release();
        return;
      }
      _installPeerCallbacks();
      _localStream = await navigator.mediaDevices.getUserMedia(
        <String, dynamic>{
          'audio': true,
          'video': hasVideo ? <String, dynamic>{'facingMode': 'user'} : false,
        },
      );
      if (_ended) {
        await _release();
        return;
      }
      localRenderer.srcObject = _localStream;
      for (final MediaStreamTrack track in _localStream!.getTracks()) {
        await _peer!.addTrack(track, _localStream!);
      }

      if (incoming) {
        final CallSignal? offer = initialOffer;
        if (offer == null || offer.sdp == null) {
          throw StateError('来电缺少 SDP offer');
        }
        for (final CallSignal signal in initialSignals) {
          _queueSignal(signal);
        }
        await _acceptOffer(offer);
      } else {
        await _createOffer();
      }
    } on Object catch (exception) {
      if (_ended) {
        return;
      }
      _error = '无法建立通话：$exception';
      _notify();
      await hangUp(reason: CallEndReason.setupFailed);
    }
  }

  void toggleMicrophone() {
    if (_ended) {
      return;
    }
    _microphoneMuted = !_microphoneMuted;
    for (final MediaStreamTrack track
        in _localStream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = !_microphoneMuted;
    }
    _notify();
  }

  Future<void> switchCamera() async {
    if (_ended) {
      return;
    }
    final List<MediaStreamTrack> tracks =
        _localStream?.getVideoTracks() ?? <MediaStreamTrack>[];
    if (tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
    }
  }

  /// Ends the call once. [notifyRemote] is false when the other side ended it.
  Future<void> hangUp({
    String reason = CallEndReason.hangup,
    bool notifyRemote = true,
  }) async {
    if (_ended) {
      return;
    }
    _ended = true;
    _endedByRemote = !notifyRemote;
    _status = _statusFor(reason, remote: !notifyRemote);
    if (notifyRemote) {
      try {
        _realtime.sendCallEnd(
          callId: callId,
          conversationId: conversationId,
          targetUserId: targetUserId,
          reason: reason,
        );
      } on Object {
        // Local resources must still close if signaling is unavailable.
      }
    }
    _notify();
    await _release();
    _notify();
  }

  static String _statusFor(String reason, {required bool remote}) {
    if (remote) {
      return switch (reason) {
        CallEndReason.declined => '对方已拒绝',
        CallEndReason.busy => '对方忙线中',
        CallEndReason.noAnswer || CallEndReason.cancelled => '对方已取消',
        CallEndReason.setupFailed ||
        CallEndReason.connectionFailed =>
          '对方网络异常，通话已结束',
        _ => '对方已挂断',
      };
    }
    return switch (reason) {
      CallEndReason.noAnswer => '对方无应答',
      CallEndReason.cancelled => '对方已取消',
      CallEndReason.setupFailed => '通话建立失败',
      CallEndReason.connectionFailed => '网络连接失败，通话已结束',
      _ => '通话已结束',
    };
  }

  List<Map<String, dynamic>> _iceServers() => <Map<String, dynamic>>[
        <String, dynamic>{'urls': <String>[AppConfig.stunUrl]},
        if (AppConfig.turnUrl.trim().isNotEmpty)
          <String, dynamic>{
            'urls': <String>[AppConfig.turnUrl],
            if (AppConfig.turnUsername.isNotEmpty)
              'username': AppConfig.turnUsername,
            if (AppConfig.turnPassword.isNotEmpty)
              'credential': AppConfig.turnPassword,
          },
      ];

  Future<void> _createOffer() async {
    final RTCSessionDescription offer = await _peer!.createOffer(
      <String, dynamic>{
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': hasVideo,
      },
    );
    await _peer!.setLocalDescription(offer);
    final String? sdp = offer.sdp;
    if (sdp == null) {
      throw StateError('WebRTC 未生成 offer SDP');
    }
    _realtime.sendCallOffer(
      callId: callId,
      conversationId: conversationId,
      targetUserId: targetUserId,
      sdp: sdp,
      mediaType: mediaType,
    );
    _status = '正在等待对方接听…';
    _ringTimer = Timer(ringTimeout, () {
      unawaited(hangUp(reason: CallEndReason.noAnswer));
    });
    _notify();
  }

  Future<void> _acceptOffer(CallSignal offer) async {
    await _peer!.setRemoteDescription(
      RTCSessionDescription(offer.sdp, 'offer'),
    );
    _remoteDescriptionSet = true;
    await _flushCandidates();
    final RTCSessionDescription answer = await _peer!.createAnswer(
      <String, dynamic>{
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': hasVideo,
      },
    );
    await _peer!.setLocalDescription(answer);
    final String? sdp = answer.sdp;
    if (sdp == null) {
      throw StateError('WebRTC 未生成 answer SDP');
    }
    _realtime.sendCallAnswer(
      callId: callId,
      conversationId: conversationId,
      targetUserId: targetUserId,
      sdp: sdp,
      mediaType: mediaType,
    );
    _status = '已接听，正在连接媒体…';
    _startConnectTimer();
    _notify();
  }

  void _startConnectTimer() {
    _connectTimer?.cancel();
    _connectTimer = Timer(connectTimeout, () {
      unawaited(hangUp(reason: CallEndReason.connectionFailed));
    });
  }

  void _installPeerCallbacks() {
    final RTCPeerConnection peer = _peer!;
    peer.onIceCandidate = (RTCIceCandidate candidate) {
      final String? value = candidate.candidate;
      if (value == null || value.isEmpty || _ended) {
        return;
      }
      try {
        _realtime.sendIce(
          callId: callId,
          conversationId: conversationId,
          targetUserId: targetUserId,
          candidate: value,
          sdpMid: candidate.sdpMid,
          sdpMLineIndex: candidate.sdpMLineIndex,
        );
      } on Object catch (exception) {
        _error = 'ICE 发送失败：$exception';
        _notify();
      }
    };
    peer.onTrack = (RTCTrackEvent event) {
      if (_ended || event.streams.isEmpty) {
        return;
      }
      remoteRenderer.srcObject = event.streams.first;
      _status = '通话中';
      _notify();
    };
    peer.onConnectionState = (RTCPeerConnectionState state) {
      if (_ended) {
        return;
      }
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connectTimer?.cancel();
          _connectTimer = null;
          _status = '通话中';
          _notify();
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          // Often transient (network switch); WebRTC may still recover.
          _status = '网络不稳定，正在重连…';
          _notify();
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          unawaited(hangUp(reason: CallEndReason.connectionFailed));
        default:
          break;
      }
    };
  }

  void _handleEvent(RealtimeEvent event) {
    if (event is! CallSignal || event.callId != callId || _ended) {
      return;
    }
    if (event.eventName == 'call:end') {
      unawaited(
        hangUp(
          reason: event.reason ?? CallEndReason.hangup,
          notifyRemote: false,
        ),
      );
    } else if (event.eventName == 'call:answer' && event.sdp != null) {
      unawaited(_applyAnswer(event));
    } else if (event.eventName == 'call:ice') {
      _queueSignal(event);
    }
  }

  Future<void> _applyAnswer(CallSignal signal) async {
    if (_remoteDescriptionSet || _peer == null) {
      // Another device of the callee may also answer; only the first counts.
      return;
    }
    _ringTimer?.cancel();
    _ringTimer = null;
    try {
      await _peer!.setRemoteDescription(
        RTCSessionDescription(signal.sdp, 'answer'),
      );
      _remoteDescriptionSet = true;
      await _flushCandidates();
      _status = '对方已接听，正在连接媒体…';
      _startConnectTimer();
      _notify();
    } on Object catch (exception) {
      _error = '处理应答失败：$exception';
      _notify();
    }
  }

  void _queueSignal(CallSignal signal) {
    final String? candidate = signal.candidate;
    if (candidate == null) {
      return;
    }
    final RTCIceCandidate ice = RTCIceCandidate(
      candidate,
      signal.sdpMid,
      signal.sdpMLineIndex,
    );
    if (_remoteDescriptionSet) {
      unawaited(_addCandidate(ice));
    } else {
      _pendingCandidates.add(ice);
    }
  }

  Future<void> _addCandidate(RTCIceCandidate candidate) async {
    try {
      await _peer?.addCandidate(candidate);
    } on Object catch (exception) {
      _error = '处理 ICE candidate 失败：$exception';
      _notify();
    }
  }

  Future<void> _flushCandidates() async {
    final List<RTCIceCandidate> queued =
        List<RTCIceCandidate>.from(_pendingCandidates);
    _pendingCandidates.clear();
    for (final RTCIceCandidate candidate in queued) {
      await _addCandidate(candidate);
    }
  }

  Future<void> _release() async {
    if (_released) {
      return;
    }
    _released = true;
    _ringTimer?.cancel();
    _ringTimer = null;
    _connectTimer?.cancel();
    _connectTimer = null;
    if (_counted) {
      _counted = false;
      _activeCalls -= 1;
    }
    final StreamSubscription<RealtimeEvent>? subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    for (final MediaStreamTrack track
        in _localStream?.getTracks() ?? <MediaStreamTrack>[]) {
      await track.stop();
    }
    await _localStream?.dispose();
    _localStream = null;
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    await _peer?.close();
    _peer = null;
    await localRenderer.dispose();
    await remoteRenderer.dispose();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_ended) {
      _ended = true;
      try {
        _realtime.sendCallEnd(
          callId: callId,
          conversationId: conversationId,
          targetUserId: targetUserId,
          reason: CallEndReason.screenClosed,
        );
      } on Object {
        // Ignore signaling failure during widget teardown.
      }
    }
    unawaited(_release());
    super.dispose();
  }
}
