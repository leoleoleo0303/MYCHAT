import 'dart:async';

import 'package:flutter/material.dart';

import '../models/short_video_models.dart';
import '../services/api_client.dart';
import '../state/app_controller.dart';
import '../state/app_route_observer.dart';
import '../widgets/common_widgets.dart';
import '../widgets/short_video_player.dart';
import '../widgets/short_video_sheets.dart';

final class ShortVideosScreen extends StatefulWidget {
  const ShortVideosScreen({
    required this.controller,
    required this.active,
    super.key,
  });

  final AppController controller;
  final bool active;

  @override
  State<ShortVideosScreen> createState() => _ShortVideosScreenState();
}

final class _ShortVideosScreenState extends State<ShortVideosScreen>
    with RouteAware {
  final PageController _pages = PageController();
  final List<ShortVideoItem> _items = <ShortVideoItem>[];
  final Set<String> _pending = <String>{};
  ShortVideoFeedMode _mode = ShortVideoFeedMode.recommended;
  PageRoute<dynamic>? _route;
  bool _routeVisible = true;
  bool _dialogOpen = false;
  bool _searching = false;
  bool _loading = false;
  bool _started = false;
  int _index = 0;
  int _request = 0;
  int? _nextOffset = 0;
  String? _snapshot;
  String? _loadError;
  String _query = '';
  String _keywords = '';

  ApiClient get _api => widget.controller.api;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && route != _route) {
      appRouteObserver.unsubscribe(this);
      _route = route;
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didUpdateWidget(ShortVideosScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_started) _start();
  }

  @override
  void didPushNext() => setState(() => _routeVisible = false);

  @override
  void didPopNext() => setState(() => _routeVisible = true);

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    _pages.dispose();
    super.dispose();
  }

  void _start() {
    _started = true;
    unawaited(_load());
  }

  void _reset({
    ShortVideoFeedMode? mode,
    String query = '',
    String keywords = '',
  }) {
    if (_pages.hasClients) _pages.jumpToPage(0);
    setState(() {
      _mode = mode ?? _mode;
      _query = query;
      _keywords = keywords;
      _request++;
      _index = 0;
      _items.clear();
      _nextOffset = 0;
      _snapshot = null;
      _loading = false;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final int? offset = _nextOffset;
    if (_loading || offset == null) return;
    final int request = _request;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final page = await _api.getShortVideos(
        mode: _mode,
        query: _query,
        keywords: _keywords,
        offset: offset,
        snapshot: _snapshot,
      );
      if (!mounted || request != _request) return;
      setState(() {
        final Set<String> seen = _items.map((item) => item.id).toSet();
        _items.addAll(page.items.where((item) => seen.add(item.id)));
        _nextOffset = page.nextOffset;
        _snapshot = page.snapshot;
      });
    } on Object catch (error) {
      if (mounted && request == _request) {
        setState(() => _loadError = error.toString());
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _notice(String message) {
    if (!mounted || !widget.active) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<T?> _modal<T>(Future<T?> Function() show) async {
    setState(() => _dialogOpen = true);
    try {
      return await show();
    } finally {
      if (mounted) setState(() => _dialogOpen = false);
    }
  }

  Future<void> _upload() async {
    final bool? uploaded = await _modal(
      () => showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        isDismissible: false,
        enableDrag: false,
        isScrollControlled: true,
        builder: (context) => ShortVideoUploadSheet(api: _api),
      ),
    );
    if (uploaded == true && mounted) {
      _reset(mode: ShortVideoFeedMode.recommended);
      _notice('短视频已发布');
    }
  }

  Future<void> _search() async {
    final result = await _modal(
      () => showDialog<({String query, bool ai})>(
        context: context,
        builder: (context) => _ShortVideoSearchDialog(
          initialQuery: _query,
          canUseAi: widget.controller.ai.settings.chatReady,
        ),
      ),
    );
    if (result == null || !mounted) return;
    String keywords = '';
    if (result.ai && result.query.isNotEmpty) {
      setState(() => _searching = true);
      try {
        keywords = await widget.controller.ai
            .shortVideoSearchKeywords(result.query)
            .timeout(const Duration(seconds: 12));
      } on Object {
        _notice('AI 未能解析搜索词，已按原词搜索');
      } finally {
        if (mounted) setState(() => _searching = false);
      }
    }
    if (mounted) {
      _reset(
        mode: ShortVideoFeedMode.recommended,
        query: result.query,
        keywords: keywords,
      );
    }
  }

  Future<void> _comments(ShortVideoItem item) => _modal(
    () => showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => ShortVideoCommentsSheet(
        api: _api,
        videoId: item.id,
        onPosted: () {
          if (mounted) setState(() => item.commentCount++);
        },
      ),
    ),
  );

  Future<void> _change(
    String key,
    Future<void> Function() save,
    VoidCallback update,
  ) async {
    if (!_pending.add(key)) return;
    setState(() {});
    try {
      await save();
      if (mounted) setState(update);
    } on Object catch (error) {
      _notice(error.toString());
    } finally {
      if (mounted) setState(() => _pending.remove(key));
    }
  }

  void _like(ShortVideoItem item) {
    final bool enabled = !item.liked;
    unawaited(
      _change(
        'like-${item.id}',
        () => _api.setShortVideoLike(item.id, enabled),
        () {
          for (final ShortVideoItem video in _items) {
            if (video.id == item.id && video.liked != enabled) {
              video.liked = enabled;
              video.likeCount += enabled ? 1 : -1;
            }
          }
        },
      ),
    );
  }

  void _save(ShortVideoItem item) {
    final bool enabled = !item.saved;
    unawaited(
      _change(
        'save-${item.id}',
        () => _api.setShortVideoSaved(item.id, enabled),
        () {
          for (final ShortVideoItem video in _items) {
            if (video.id == item.id) video.saved = enabled;
          }
        },
      ),
    );
  }

  void _follow(ShortVideoItem item) {
    final bool enabled = !item.following;
    unawaited(
      _change(
        'follow-${item.authorId}',
        () => _api.setShortVideoFollow(item.authorId, enabled),
        () {
          for (final ShortVideoItem video in _items) {
            if (video.authorId == item.authorId) video.following = enabled;
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool toolBusy = _dialogOpen || _searching;
    return Column(
      children: <Widget>[
        PageHeader(
          title: '短视频',
          actions: <Widget>[
            IconButton(
              tooltip: '刷新短视频',
              onPressed: toolBusy
                  ? null
                  : () => _reset(query: _query, keywords: _keywords),
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: '搜索短视频',
              onPressed: toolBusy ? null : _search,
              icon: const Icon(Icons.search),
            ),
            IconButton.filledTonal(
              tooltip: '发布短视频',
              onPressed: toolBusy ? null : _upload,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        if (_query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: InputChip(
                avatar: const Icon(Icons.search, size: 18),
                label: Text(
                  _query,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                deleteButtonTooltipMessage: '清除搜索',
                onDeleted: toolBusy ? null : _reset,
              ),
            ),
          )
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              children: <Widget>[
                for (final (ShortVideoFeedMode mode, String label) in const [
                  (ShortVideoFeedMode.recommended, '推荐'),
                  (ShortVideoFeedMode.following, '关注'),
                  (ShortVideoFeedMode.saved, '收藏'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _mode == mode,
                    onSelected: toolBusy ? null : (_) => _reset(mode: mode),
                  ),
              ],
            ),
          ),
        if (_searching) const LinearProgressIndicator(),
        Expanded(child: _buildFeed()),
      ],
    );
  }

  Widget _buildFeed() {
    if (_items.isEmpty) {
      if (_loading) return const LoadingView(label: '正在加载短视频');
      final String? error = _loadError;
      if (error != null) return ErrorView(message: error, onRetry: _load);
      final String message = _query.isNotEmpty
          ? '没有找到相关视频'
          : switch (_mode) {
              ShortVideoFeedMode.recommended => '还没有短视频，点击右上角发布。',
              ShortVideoFeedMode.following => '关注发布者后，可以在这里查看他们的视频。',
              ShortVideoFeedMode.saved => '收藏的视频会显示在这里。',
            };
      return EmptyView(icon: Icons.play_circle_outline, message: message);
    }
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: PageView.builder(
            controller: _pages,
            scrollDirection: Axis.vertical,
            itemCount: _items.length + (_nextOffset == null ? 0 : 1),
            onPageChanged: (index) {
              setState(() => _index = index);
              if (index >= _items.length - 2 && _loadError == null)
                unawaited(_load());
            },
            itemBuilder: (context, index) {
              if (index < _items.length)
                return _buildVideo(_items[index], index);
              if (_loading)
                return const Center(child: CircularProgressIndicator());
              return Center(
                child: FilledButton.tonal(
                  onPressed: _load,
                  child: Text(_loadError == null ? '加载更多' : '重新加载视频'),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildVideo(ShortVideoItem item, int index) {
    final bool current = widget.active && index == _index;
    final bool own = widget.controller.session?.user.id == item.authorId;
    return Stack(
      key: ValueKey<String>(item.id),
      fit: StackFit.expand,
      children: <Widget>[
        if (current)
          ShortVideoPlayer(
            api: _api,
            video: item,
            suspended: !_routeVisible || _dialogOpen || _searching,
          ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 200,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[Colors.transparent, Color(0xdd000000)],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 64,
          bottom: 16,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '@${item.authorName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.caption,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
              if (item.tags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    item.tags.map((tag) => '#$tag').join('  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
            ],
          ),
        ),
        Positioned(
          right: 6,
          bottom: 12,
          child: Column(
            children: <Widget>[
              if (!own)
                _VideoAction(
                  label: item.following ? '取消关注' : '关注发布者',
                  icon: item.following
                      ? Icons.person_remove_outlined
                      : Icons.person_add_alt_1_outlined,
                  onPressed: _pending.contains('follow-${item.authorId}')
                      ? null
                      : () => _follow(item),
                ),
              _VideoAction(
                label: item.liked ? '取消点赞' : '点赞',
                icon: item.liked ? Icons.favorite : Icons.favorite_border,
                color: item.liked ? Colors.pinkAccent : Colors.white,
                count: item.likeCount,
                onPressed: _pending.contains('like-${item.id}')
                    ? null
                    : () => _like(item),
              ),
              _VideoAction(
                label: item.saved ? '取消收藏' : '收藏视频',
                icon: item.saved ? Icons.bookmark : Icons.bookmark_border,
                color: item.saved ? Colors.amberAccent : Colors.white,
                onPressed: _pending.contains('save-${item.id}')
                    ? null
                    : () => _save(item),
              ),
              _VideoAction(
                label: '查看评论',
                icon: Icons.chat_bubble_outline,
                count: item.commentCount,
                onPressed: () => _comments(item),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

final class _VideoAction extends StatelessWidget {
  const _VideoAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.count,
    this.color = Colors.white,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final int? count;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      IconButton(
        tooltip: label,
        color: color,
        disabledColor: Colors.white54,
        onPressed: onPressed,
        icon: Icon(icon),
      ),
      if (count != null)
        Text(
          '$count',
          style: const TextStyle(color: Colors.white, fontSize: 12),
        ),
    ],
  );
}

final class _ShortVideoSearchDialog extends StatefulWidget {
  const _ShortVideoSearchDialog({
    required this.initialQuery,
    required this.canUseAi,
  });

  final String initialQuery;
  final bool canUseAi;

  @override
  State<_ShortVideoSearchDialog> createState() =>
      _ShortVideoSearchDialogState();
}

final class _ShortVideoSearchDialogState
    extends State<_ShortVideoSearchDialog> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  bool _ai = false;

  void _submit() =>
      Navigator.pop(context, (query: _query.text.trim(), ai: _ai));

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('搜索短视频'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextField(
            autofocus: true,
            controller: _query,
            maxLength: 200,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(hintText: '标题、标签或发布者'),
          ),
          if (widget.canUseAi)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _ai,
              onChanged: (value) => setState(() => _ai = value ?? false),
              title: const Text('用我的 AI 配置解析'),
              subtitle: const Text('本次搜索词会发送给你配置的服务。'),
            ),
        ],
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('搜索')),
    ],
  );
}
