import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';

import '../models/json_helpers.dart';
import 'music_download.dart';

enum MusicSourceKind { local, online, link }

/// One playable item. Native platforms play local files from [uri] (a file
/// path); the web keeps the picked file's [bytes] in memory instead.
final class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.title,
    required this.kind,
    this.artist = '',
    this.uri,
    this.bytes,
    this.mimeType,
    this.duration,
    this.license,
    this.pageUrl,
    this.artworkUrl,
    this.provider,
  });

  factory MusicTrack.fromOpenverse(JsonMap json) {
    final String license = <String>[
      'CC',
      (optionalString(json, 'license') ?? '').toUpperCase(),
      optionalString(json, 'license_version') ?? '',
    ].where((String part) => part.isNotEmpty).join(' ');
    final Object? rawDuration = json['duration'];
    final int? millis = rawDuration is num ? rawDuration.toInt() : null;
    return MusicTrack(
      id: 'ov:${requireString(json, 'id')}',
      title: (optionalString(json, 'title') ?? '').trim().isEmpty
          ? '未命名'
          : optionalString(json, 'title')!.trim(),
      artist: (optionalString(json, 'creator') ?? '').trim(),
      kind: MusicSourceKind.online,
      uri: requireString(json, 'url'),
      duration: millis == null || millis <= 0 ? null : Duration(milliseconds: millis),
      license: license == 'CC' ? null : license,
      pageUrl: optionalString(json, 'foreign_landing_url'),
      artworkUrl: optionalString(json, 'thumbnail'),
      provider: optionalString(json, 'source') ?? optionalString(json, 'provider'),
    );
  }

  final String id;
  final String title;
  final String artist;
  final MusicSourceKind kind;
  final String? uri;
  final Uint8List? bytes;
  final String? mimeType;
  final Duration? duration;
  final String? license;
  final String? pageUrl;
  final String? artworkUrl;
  final String? provider;

  String get subtitle {
    final List<String> parts = <String>[
      if (artist.isNotEmpty) artist,
      switch (kind) {
        MusicSourceKind.local => '本地',
        MusicSourceKind.online => provider == null ? '在线' : '在线 · $provider',
        MusicSourceKind.link => '网络链接',
      },
      if (license != null) license!,
    ];
    return parts.join(' · ');
  }
}

final class MusicSearchPage {
  const MusicSearchPage({
    required this.tracks,
    required this.page,
    required this.pageCount,
    required this.total,
  });

  final List<MusicTrack> tracks;
  final int page;
  final int pageCount;
  final int total;

  bool get hasMore => page < pageCount;
}

final class MusicException implements Exception {
  const MusicException(this.message);
  final String message;

  @override
  String toString() => message;
}

enum MusicRepeat {
  all('列表循环'),
  one('单曲循环'),
  off('顺序播放');

  const MusicRepeat(this.label);
  final String label;
}

/// App-wide audio player. Playback uses libmpv through media_kit on
/// Android/iOS/Windows/Linux/macOS, which decodes practically every audio
/// format (MP3, FLAC, WAV, AAC, M4A, OGG, OPUS, WMA, APE, ALAC, DSD...).
/// The web build plays through the browser, so it supports what the browser
/// supports (MP3, AAC/M4A, WAV, OGG, OPUS, FLAC in current browsers).
///
/// The queue is managed here rather than with a media_kit playlist so web
/// in-memory files and remote URLs behave the same way.
final class MusicService extends ChangeNotifier {
  MusicService({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final math.Random _random = math.Random();
  Player? _player;
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];
  final List<MusicTrack> _queue = <MusicTrack>[];
  int _index = -1;
  bool _playing = false;
  bool _buffering = false;
  bool _shuffle = false;
  MusicRepeat _repeat = MusicRepeat.all;
  double _volume = 80;
  String? _error;
  bool _disposed = false;
  int _openToken = 0;

  /// Updated several times per second; listen to these instead of the whole
  /// service so only the progress bar rebuilds.
  final ValueNotifier<Duration> position = ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> duration = ValueNotifier<Duration>(Duration.zero);

  static const String openverseEndpoint = 'https://api.openverse.org/v1/audio/';

  /// File extensions offered by the local file picker.
  static const List<String> audioExtensions = <String>[
    'mp3', 'flac', 'wav', 'aac', 'm4a', 'ogg', 'oga', 'opus', 'wma', 'ape',
    'alac', 'aiff', 'aif', 'mka', 'webm', 'mp2', 'mpc', 'wv', 'tta', 'dsf',
    'dff', 'amr', 'ac3', 'dts', 'mid', 'midi', 'caf', 'au', 'mp4', '3gp',
  ];

  List<MusicTrack> get queue => List<MusicTrack>.unmodifiable(_queue);
  int get index => _index;
  MusicTrack? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;
  bool get playing => _playing;
  bool get buffering => _buffering;
  bool get shuffle => _shuffle;
  MusicRepeat get repeat => _repeat;
  double get volume => _volume;
  String? get error => _error;
  bool get hasQueue => _queue.isNotEmpty;

  static bool isAudioFileName(String name) {
    final int dot = name.lastIndexOf('.');
    return dot > 0 && audioExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  static String titleFromFileName(String name) {
    final int dot = name.lastIndexOf('.');
    return (dot > 0 ? name.substring(0, dot) : name).replaceAll('_', ' ').trim();
  }

  static String? mimeForFileName(String name) {
    final int dot = name.lastIndexOf('.');
    final String ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
    return switch (ext) {
      'mp3' || 'mp2' => 'audio/mpeg',
      'flac' => 'audio/flac',
      'wav' => 'audio/wav',
      'aac' => 'audio/aac',
      'm4a' || 'mp4' || 'alac' => 'audio/mp4',
      'ogg' || 'oga' => 'audio/ogg',
      'opus' => 'audio/opus',
      'webm' => 'audio/webm',
      'wma' => 'audio/x-ms-wma',
      'amr' => 'audio/amr',
      'aiff' || 'aif' => 'audio/aiff',
      _ => null,
    };
  }

  Player _ensurePlayer() {
    final Player? existing = _player;
    if (existing != null) {
      return existing;
    }
    final Player player = Player(
      configuration: const PlayerConfiguration(title: 'MyWechat 音乐'),
    );
    _player = player;
    unawaited(player.setVolume(_volume));
    unawaited(player.setPlaylistMode(PlaylistMode.none));
    _subscriptions.addAll(<StreamSubscription<Object?>>[
      player.stream.playing.listen((bool value) {
        if (_playing != value) {
          _playing = value;
          _notify();
        }
      }),
      player.stream.buffering.listen((bool value) {
        if (_buffering != value) {
          _buffering = value;
          _notify();
        }
      }),
      player.stream.position.listen((Duration value) => position.value = value),
      player.stream.duration.listen((Duration value) => duration.value = value),
      player.stream.completed.listen((bool done) {
        if (done) {
          unawaited(_handleCompleted());
        }
      }),
      player.stream.error.listen((String message) {
        if (message.trim().isEmpty) {
          return;
        }
        _error = '无法播放：$message';
        _notify();
      }),
    ]);
    return player;
  }

  /// Appends [tracks]; plays the first new one when [play] is true.
  Future<void> addAll(List<MusicTrack> tracks, {bool play = true}) async {
    if (tracks.isEmpty) {
      return;
    }
    final int first = _queue.length;
    _queue.addAll(tracks);
    _notify();
    if (play || _index < 0) {
      await playAt(first, autoplay: play);
    }
  }

  /// Plays [track], reusing its queue entry if it is already queued.
  Future<void> playTrack(MusicTrack track) async {
    final int existing = _queue.indexWhere((MusicTrack item) => item.id == track.id);
    if (existing >= 0) {
      await playAt(existing);
      return;
    }
    _queue.add(track);
    await playAt(_queue.length - 1);
  }

  Future<void> playAt(int index, {bool autoplay = true}) async {
    if (index < 0 || index >= _queue.length) {
      return;
    }
    final int token = ++_openToken;
    _index = index;
    _error = null;
    position.value = Duration.zero;
    duration.value = _queue[index].duration ?? Duration.zero;
    _notify();
    final MusicTrack track = _queue[index];
    try {
      final Media media = await _mediaFor(track);
      if (token != _openToken) {
        return;
      }
      await _ensurePlayer().open(media, play: autoplay);
    } on Object catch (error) {
      if (token == _openToken) {
        _error = '无法播放「${track.title}」：$error';
        _notify();
      }
    }
  }

  Future<Media> _mediaFor(MusicTrack track) async {
    final Uint8List? bytes = track.bytes;
    if (bytes != null) {
      return Media.memory(bytes, type: track.mimeType);
    }
    final String? uri = track.uri;
    if (uri == null || uri.isEmpty) {
      throw const MusicException('没有可播放的地址');
    }
    if (track.kind != MusicSourceKind.local &&
        downloadRemoteBeforePlay &&
        uri.startsWith('http')) {
      _buffering = true;
      _notify();
      try {
        return Media(await downloadToCache(_http, uri, track.id));
      } on Object catch (error) {
        throw MusicException('下载失败：$error');
      } finally {
        _buffering = false;
        _notify();
      }
    }
    return Media(uri);
  }

  Future<void> togglePlay() async {
    if (_index < 0) {
      if (_queue.isNotEmpty) {
        await playAt(0);
      }
      return;
    }
    final Player? player = _player;
    if (player == null) {
      await playAt(_index);
      return;
    }
    if (_error != null) {
      await playAt(_index);
      return;
    }
    await player.playOrPause();
  }

  Future<void> next() => _advance(manual: true);

  Future<void> previous() async {
    if (_queue.isEmpty) {
      return;
    }
    if (position.value > const Duration(seconds: 3) && _player != null) {
      await seek(Duration.zero);
      return;
    }
    final int target = _index <= 0 ? _queue.length - 1 : _index - 1;
    await playAt(target);
  }

  Future<void> _handleCompleted() async {
    if (_repeat == MusicRepeat.one && _index >= 0) {
      await playAt(_index);
      return;
    }
    await _advance(manual: false);
  }

  Future<void> _advance({required bool manual}) async {
    if (_queue.isEmpty) {
      return;
    }
    if (_shuffle && _queue.length > 1) {
      int target = _index;
      while (target == _index) {
        target = _random.nextInt(_queue.length);
      }
      await playAt(target);
      return;
    }
    final bool atEnd = _index >= _queue.length - 1;
    if (atEnd && !manual && _repeat == MusicRepeat.off) {
      _playing = false;
      _notify();
      return;
    }
    await playAt(atEnd ? 0 : _index + 1);
  }

  Future<void> seek(Duration value) async {
    final Player? player = _player;
    if (player == null) {
      return;
    }
    position.value = value;
    await player.seek(value);
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0, 100).toDouble();
    _notify();
    await _player?.setVolume(_volume);
  }

  void cycleRepeat() {
    _repeat = MusicRepeat.values[(_repeat.index + 1) % MusicRepeat.values.length];
    _notify();
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    _notify();
  }

  Future<void> removeAt(int index) async {
    if (index < 0 || index >= _queue.length) {
      return;
    }
    final bool wasCurrent = index == _index;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      await stop();
      return;
    }
    if (index < _index) {
      _index -= 1;
    } else if (wasCurrent) {
      final int target = _index >= _queue.length ? 0 : _index;
      if (_playing) {
        await playAt(target);
        return;
      }
      _index = -1;
      await _player?.stop();
    }
    _notify();
  }

  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _queue.length) {
      return;
    }
    final MusicTrack? playing = current;
    // Flutter's reorder callbacks report the target index before removal.
    final int target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    final MusicTrack moved = _queue.removeAt(oldIndex);
    _queue.insert(target.clamp(0, _queue.length), moved);
    if (playing != null) {
      _index = _queue.indexOf(playing);
    }
    _notify();
  }

  Future<void> stop() async {
    _openToken += 1;
    await _player?.stop();
    _playing = false;
    if (_queue.isEmpty) {
      _index = -1;
    }
    position.value = Duration.zero;
    _notify();
  }

  Future<void> clear() async {
    _queue.clear();
    _index = -1;
    _error = null;
    await stop();
  }

  void clearError() {
    _error = null;
    _notify();
  }

  /// Searches Creative Commons audio through the Openverse API (Jamendo,
  /// Freesound, Wikimedia Commons and others). Requests go straight from
  /// the device; Openverse allows browser CORS.
  Future<MusicSearchPage> search(
    String query, {
    int page = 1,
    bool musicOnly = true,
  }) async {
    final String q = query.trim();
    if (q.isEmpty) {
      throw const MusicException('请输入关键词');
    }
    final Uri uri = Uri.parse(openverseEndpoint).replace(
      queryParameters: <String, String>{
        'q': q,
        'page': '$page',
        'page_size': '20',
        if (musicOnly) 'category': 'music',
      },
    );
    http.Response response;
    try {
      response = await _http
          .get(uri, headers: const <String, String>{'Accept': 'application/json'})
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const MusicException('搜索超时，请检查网络后重试');
    } on Object catch (error) {
      throw MusicException('无法连接音乐搜索服务：$error');
    }
    if (response.statusCode == 429) {
      throw const MusicException('搜索太频繁，请稍后再试');
    }
    if (response.statusCode != 200) {
      throw MusicException('搜索失败（${response.statusCode}）');
    }
    final JsonMap json;
    try {
      json = requireJsonMap(jsonDecode(utf8.decode(response.bodyBytes)));
    } on Object {
      throw const MusicException('搜索服务返回了无效数据');
    }
    final Object? results = json['results'];
    final List<MusicTrack> tracks = <MusicTrack>[];
    if (results is List<Object?>) {
      for (final Object? item in results) {
        if (item is! Map<String, dynamic>) {
          continue;
        }
        try {
          final MusicTrack track = MusicTrack.fromOpenverse(item);
          if (track.uri != null && track.uri!.startsWith('https://')) {
            tracks.add(track);
          }
        } on Object {
          // Skip malformed entries.
        }
      }
    }
    return MusicSearchPage(
      tracks: tracks,
      page: optionalInt(json, 'page') ?? page,
      pageCount: optionalInt(json, 'page_count') ?? page,
      total: optionalInt(json, 'result_count') ?? tracks.length,
    );
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final StreamSubscription<Object?> subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_player?.dispose());
    _http.close();
    position.dispose();
    duration.dispose();
    super.dispose();
  }
}

String formatTrackDuration(Duration value) {
  final int total = value.inSeconds;
  final int hours = total ~/ 3600;
  final String minutes = ((total % 3600) ~/ 60).toString().padLeft(hours > 0 ? 2 : 1, '0');
  final String seconds = (total % 60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}
