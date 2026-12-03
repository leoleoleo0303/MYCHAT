import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/music_service.dart';
import '../widgets/common_widgets.dart';

/// "音乐" tab: now-playing panel, the play queue, and online search.
final class MusicScreen extends StatefulWidget {
  const MusicScreen({required this.music, super.key});

  final MusicService music;

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

final class _MusicScreenState extends State<MusicScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final TextEditingController _query = TextEditingController();
  final List<MusicTrack> _results = <MusicTrack>[];
  bool _musicOnly = true;
  bool _searching = false;
  bool _picking = false;
  String? _searchError;
  MusicSearchPage? _lastPage;
  String _lastQuery = '';

  MusicService get _music => widget.music;

  static const List<String> _suggestions = <String>[
    'piano', 'lofi', 'jazz', 'guitar', 'chill', 'classical', 'rock', 'ambient',
  ];

  Future<void> _pickLocal() async {
    if (_picking) {
      return;
    }
    setState(() => _picking = true);
    try {
      final TargetPlatform platform = defaultTargetPlatform;
      // Android's picker filters by MIME type and hides formats it does not
      // know (APE, DSF...), so it shows every file and the list is filtered
      // here instead. iOS only offers its audio picker.
      final FileType type = kIsWeb
          ? FileType.custom
          : platform == TargetPlatform.android
              ? FileType.any
              : platform == TargetPlatform.iOS
                  ? FileType.audio
                  : FileType.custom;
      final FilePickerResult? result = await FilePicker.pickFiles(
        dialogTitle: '选择音乐文件',
        type: type,
        allowedExtensions: type == FileType.custom ? MusicService.audioExtensions : null,
        allowMultiple: true,
        withData: kIsWeb,
      );
      if (result == null || !mounted) {
        return;
      }
      final List<MusicTrack> tracks = <MusicTrack>[];
      int skipped = 0;
      final int stamp = DateTime.now().microsecondsSinceEpoch;
      for (final PlatformFile file in result.files) {
        if (type == FileType.any && !MusicService.isAudioFileName(file.name)) {
          skipped += 1;
          continue;
        }
        final String? path = kIsWeb ? null : file.path;
        final Uint8List? bytes = kIsWeb ? file.bytes : null;
        if (path == null && bytes == null) {
          skipped += 1;
          continue;
        }
        tracks.add(
          MusicTrack(
            id: 'local:${path ?? '${file.name}:${file.size}:$stamp'}',
            title: MusicService.titleFromFileName(file.name),
            kind: MusicSourceKind.local,
            uri: path,
            bytes: bytes,
            mimeType: MusicService.mimeForFileName(file.name),
          ),
        );
      }
      if (skipped > 0) {
        _snack('已跳过 $skipped 个不是音频的文件');
      }
      await _music.addAll(tracks);
      _tabs.animateTo(0);
    } on Object catch (error) {
      _snack('无法读取文件：$error');
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  Future<void> _addLink() async {
    final TextEditingController editor = TextEditingController();
    final String? url = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('播放网络音乐链接'),
        content: TextField(
          controller: editor,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'https://example.com/song.mp3',
            helperText: '音频文件或电台流地址（http/https）',
          ),
          onSubmitted: (String value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, editor.text.trim()),
            child: const Text('播放'),
          ),
        ],
      ),
    );
    editor.dispose();
    if (url == null || url.isEmpty) {
      return;
    }
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      _snack('请输入 http 或 https 地址');
      return;
    }
    final String name = uri.pathSegments.isEmpty || uri.pathSegments.last.isEmpty
        ? uri.host
        : Uri.decodeComponent(uri.pathSegments.last);
    await _music.playTrack(
      MusicTrack(
        id: 'link:$url',
        title: MusicService.titleFromFileName(name),
        artist: uri.host,
        kind: MusicSourceKind.link,
        uri: url,
      ),
    );
    _tabs.animateTo(0);
  }

  Future<void> _search({bool more = false}) async {
    final String query = more ? _lastQuery : _query.text.trim();
    if (query.isEmpty || _searching) {
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
      if (!more) {
        _results.clear();
        _lastPage = null;
      }
    });
    try {
      final MusicSearchPage page = await _music.search(
        query,
        page: more ? (_lastPage?.page ?? 0) + 1 : 1,
        musicOnly: _musicOnly,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _lastQuery = query;
        _lastPage = page;
        final Set<String> known = _results.map((MusicTrack item) => item.id).toSet();
        _results.addAll(page.tracks.where((MusicTrack item) => known.add(item.id)));
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() => _searchError = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _searching = false);
      }
    }
  }

  void _snack(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surface,
      child: Column(
        children: <Widget>[
          PageHeader(
            title: '音乐',
            subtitle: kIsWeb ? '浏览器解码 · 桌面和手机端支持全部格式' : '本地全格式 · 在线免费音乐',
            actions: <Widget>[
              IconButton(
                tooltip: '添加本地音乐',
                onPressed: _picking ? null : _pickLocal,
                icon: const Icon(Icons.library_music_outlined),
              ),
              IconButton(
                tooltip: '播放网络链接',
                onPressed: _addLink,
                icon: const Icon(Icons.link),
              ),
            ],
          ),
          Material(
            color: colors.surfaceContainerLow,
            child: TabBar(
              controller: _tabs,
              dividerHeight: 0,
              tabs: const <Widget>[
                Tab(text: '播放列表'),
                Tab(text: '在线搜索'),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: <Widget>[
                _queueTab(context),
                _searchTab(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _queueTab(BuildContext context) => ListenableBuilder(
        listenable: _music,
        builder: (BuildContext context, Widget? child) {
          final List<MusicTrack> queue = _music.queue;
          return CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(child: _NowPlaying(music: _music)),
              if (_music.error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.error_outline),
                        title: Text(_music.error!, maxLines: 3),
                        trailing: IconButton(
                          tooltip: '关闭',
                          onPressed: _music.clearError,
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: SectionLabel(
                  '播放列表 · ${queue.length} 首',
                  trailing: queue.isEmpty
                      ? null
                      : TextButton(
                          onPressed: _music.clear,
                          child: const Text('清空'),
                        ),
                ),
              ),
              if (queue.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: <Widget>[
                        const EmptyView(
                          icon: Icons.queue_music,
                          message: '播放列表为空\n添加本地音乐，或到“在线搜索”找免费音乐',
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: <Widget>[
                            FilledButton.icon(
                              onPressed: _picking ? null : _pickLocal,
                              icon: const Icon(Icons.library_music_outlined),
                              label: const Text('添加本地音乐'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _tabs.animateTo(1),
                              icon: const Icon(Icons.travel_explore),
                              label: const Text('在线搜索'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              else
                SliverReorderableList(
                  itemCount: queue.length,
                  onReorder: _music.reorder,
                  itemBuilder: (BuildContext context, int index) {
                    final MusicTrack track = queue[index];
                    final bool current = index == _music.index;
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey<String>('${track.id}#$index'),
                      index: index,
                      child: Material(
                        color: Colors.transparent,
                        child: _TrackTile(
                          track: track,
                          highlighted: current,
                          leading: current && _music.playing
                              ? Icon(Icons.graphic_eq, color: Theme.of(context).colorScheme.primary)
                              : Text(
                                  '${index + 1}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                          onTap: () => _music.playAt(index),
                          trailing: IconButton(
                            tooltip: '移出列表',
                            onPressed: () => _music.removeAt(index),
                            icon: const Icon(Icons.close, size: 20),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          );
        },
      );

  Widget _searchTab(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final MusicSearchPage? page = _lastPage;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: TextField(
            controller: _query,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: '搜索歌曲、歌手、风格（英文关键词效果更好）',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(
                tooltip: '搜索',
                onPressed: _searching ? null : () => _search(),
                icon: const Icon(Icons.arrow_forward),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 6,
            runSpacing: 0,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilterChip(
                label: const Text('只看音乐'),
                selected: _musicOnly,
                onSelected: (bool value) => setState(() => _musicOnly = value),
              ),
              for (final String word in _suggestions)
                ActionChip(
                  label: Text(word),
                  onPressed: () {
                    _query.text = word;
                    unawaited(_search());
                  },
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            '来源：Openverse（Jamendo、Freesound、Wikimedia 等）的知识共享授权音频，'
            '可免费收听；转载或商用请遵守每首曲目标注的授权协议。',
            style: text.bodySmall,
          ),
        ),
        if (_searchError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              _searchError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (page != null && _results.isEmpty && !_searching)
          const Padding(
            padding: EdgeInsets.all(32),
            child: EmptyView(icon: Icons.search_off, message: '没有找到结果，换个关键词试试'),
          ),
        if (_results.isNotEmpty)
          SectionLabel('找到 ${page?.total ?? _results.length} 首 · 已显示 ${_results.length} 首'),
        for (final MusicTrack track in _results)
          _TrackTile(
            track: track,
            highlighted: _music.current?.id == track.id,
            leading: const Icon(Icons.music_note),
            onTap: () => _music.playTrack(track),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (track.pageUrl != null)
                  IconButton(
                    tooltip: '查看来源和授权',
                    onPressed: () => launchUrl(
                      Uri.parse(track.pageUrl!),
                      mode: LaunchMode.externalApplication,
                    ),
                    icon: const Icon(Icons.open_in_new, size: 20),
                  ),
                IconButton(
                  tooltip: '加入播放列表',
                  onPressed: () {
                    unawaited(_music.addAll(<MusicTrack>[track], play: false));
                    _snack('已加入播放列表：${track.title}');
                  },
                  icon: const Icon(Icons.playlist_add),
                ),
              ],
            ),
          ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (page != null && page.hasMore && _results.isNotEmpty)
          Center(
            child: TextButton(
              onPressed: () => _search(more: true),
              child: const Text('加载更多'),
            ),
          ),
      ],
    );
  }
}

final class _TrackTile extends StatelessWidget {
  const _TrackTile({
    required this.track,
    required this.highlighted,
    required this.leading,
    required this.onTap,
    this.trailing,
  });

  final MusicTrack track;
  final bool highlighted;
  final Widget leading;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Duration? length = track.duration;
    return ListTile(
      onTap: onTap,
      selected: highlighted,
      selectedTileColor: colors.primary.withValues(alpha: 0.08),
      leading: SizedBox(width: 32, child: Center(child: leading)),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        <String>[
          track.subtitle,
          if (length != null) formatTrackDuration(length),
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: trailing,
    );
  }
}

/// Artwork, title, progress, transport controls and volume.
final class _NowPlaying extends StatelessWidget {
  const _NowPlaying({required this.music});

  final MusicService music;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final MusicTrack? track = music.current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  MusicArtwork(track: track, size: 72),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          track?.title ?? '未在播放',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          track?.subtitle ?? '从播放列表选择一首歌',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              MusicProgress(music: music),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  IconButton(
                    tooltip: music.shuffle ? '随机播放：开' : '随机播放：关',
                    isSelected: music.shuffle,
                    onPressed: music.toggleShuffle,
                    icon: const Icon(Icons.shuffle),
                    selectedIcon: Icon(Icons.shuffle_on_outlined, color: theme.colorScheme.primary),
                  ),
                  IconButton(
                    tooltip: '上一首',
                    iconSize: 32,
                    onPressed: music.hasQueue ? music.previous : null,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 60,
                    height: 60,
                    child: IconButton.filled(
                      tooltip: music.playing ? '暂停' : '播放',
                      iconSize: 34,
                      onPressed: music.hasQueue ? music.togglePlay : null,
                      icon: music.buffering
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                            )
                          : Icon(music.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: '下一首',
                    iconSize: 32,
                    onPressed: music.hasQueue ? music.next : null,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                  IconButton(
                    tooltip: music.repeat.label,
                    onPressed: music.cycleRepeat,
                    icon: Icon(
                      switch (music.repeat) {
                        MusicRepeat.all => Icons.repeat,
                        MusicRepeat.one => Icons.repeat_one,
                        MusicRepeat.off => Icons.arrow_right_alt,
                      },
                    ),
                  ),
                ],
              ),
              Row(
                children: <Widget>[
                  Icon(
                    music.volume == 0 ? Icons.volume_off : Icons.volume_down,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  Expanded(
                    child: Slider(
                      value: music.volume,
                      max: 100,
                      label: '${music.volume.round()}',
                      onChanged: music.setVolume,
                    ),
                  ),
                  Text('${music.volume.round()}', style: theme.textTheme.bodySmall),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Seek bar with elapsed and total time. Rebuilds only on position ticks.
final class MusicProgress extends StatefulWidget {
  const MusicProgress({required this.music, super.key});

  final MusicService music;

  @override
  State<MusicProgress> createState() => _MusicProgressState();
}

final class _MusicProgressState extends State<MusicProgress> {
  double? _dragging;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Duration>(
        valueListenable: widget.music.duration,
        builder: (BuildContext context, Duration total, Widget? child) =>
            ValueListenableBuilder<Duration>(
          valueListenable: widget.music.position,
          builder: (BuildContext context, Duration position, Widget? child) {
            final double max = total.inMilliseconds <= 0 ? 1 : total.inMilliseconds.toDouble();
            final double value =
                (_dragging ?? position.inMilliseconds.toDouble()).clamp(0, max).toDouble();
            final TextStyle? style = Theme.of(context).textTheme.bodySmall;
            return Row(
              children: <Widget>[
                SizedBox(
                  width: 44,
                  child: Text(
                    formatTrackDuration(Duration(milliseconds: value.round())),
                    style: style,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: value,
                    max: max,
                    onChanged: total.inMilliseconds <= 0
                        ? null
                        : (double next) => setState(() => _dragging = next),
                    onChangeEnd: (double next) {
                      setState(() => _dragging = null);
                      unawaited(widget.music.seek(Duration(milliseconds: next.round())));
                    },
                  ),
                ),
                SizedBox(
                  width: 44,
                  child: Text(
                    total.inMilliseconds <= 0 ? '--:--' : formatTrackDuration(total),
                    textAlign: TextAlign.end,
                    style: style,
                  ),
                ),
              ],
            );
          },
        ),
      );
}

final class MusicArtwork extends StatelessWidget {
  const MusicArtwork({required this.track, this.size = 48, super.key});

  final MusicTrack? track;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Widget fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[colors.primary, colors.tertiary],
        ),
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: Icon(Icons.music_note_rounded, color: Colors.white, size: size * 0.5),
    );
    final String? artwork = track?.artworkUrl;
    if (artwork == null) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.network(
        artwork,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) => fallback,
        loadingBuilder: (BuildContext context, Widget child, ImageChunkEvent? progress) =>
            progress == null ? child : fallback,
      ),
    );
  }
}

/// Compact player shown above the navigation bar while a queue exists.
final class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({required this.music, required this.onOpen, super.key});

  final MusicService music;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: music,
        builder: (BuildContext context, Widget? child) {
          final MusicTrack? track = music.current;
          if (!music.hasQueue || track == null) {
            return const SizedBox.shrink();
          }
          final ThemeData theme = Theme.of(context);
          return Material(
            color: theme.colorScheme.surfaceContainer,
            child: InkWell(
              onTap: onOpen,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ValueListenableBuilder<Duration>(
                    valueListenable: music.position,
                    builder: (BuildContext context, Duration position, Widget? child) {
                      final int total = music.duration.value.inMilliseconds;
                      return LinearProgressIndicator(
                        minHeight: 2,
                        value: total <= 0 ? 0 : (position.inMilliseconds / total).clamp(0, 1).toDouble(),
                        backgroundColor: Colors.transparent,
                      );
                    },
                  ),
                  SizedBox(
                    height: 54,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: <Widget>[
                          MusicArtwork(track: track, size: 38),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  music.error ?? track.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: music.error != null ? theme.colorScheme.error : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '上一首',
                            onPressed: music.previous,
                            icon: const Icon(Icons.skip_previous_rounded),
                          ),
                          IconButton(
                            tooltip: music.playing ? '暂停' : '播放',
                            onPressed: music.togglePlay,
                            icon: Icon(
                              music.playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
                              size: 34,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          IconButton(
                            tooltip: '下一首',
                            onPressed: music.next,
                            icon: const Icon(Icons.skip_next_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
}
