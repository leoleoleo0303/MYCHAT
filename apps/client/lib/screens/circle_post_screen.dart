import 'dart:async';

import 'package:flutter/material.dart';

import '../models/circle_models.dart';
import '../models/realtime_models.dart';
import '../models/user_models.dart';
import '../state/app_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';

/// One circle post with its comments.
final class CirclePostScreen extends StatefulWidget {
  const CirclePostScreen({
    required this.controller,
    required this.circle,
    required this.post,
    super.key,
  });

  final AppController controller;
  final CircleView circle;
  final CirclePost post;

  @override
  State<CirclePostScreen> createState() => _CirclePostScreenState();
}

final class _CirclePostScreenState extends State<CirclePostScreen> {
  final TextEditingController _composer = TextEditingController();
  StreamSubscription<RealtimeEvent>? _subscription;
  List<CircleComment> _comments = const <CircleComment>[];
  String? _nextCursor;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  String? get _me => widget.controller.session?.user.id;
  bool get _canManage => widget.circle.myRole?.canManage ?? false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.controller.realtime.events.listen((
      RealtimeEvent event,
    ) {
      if (event is CirclePostsNotification && event.postId == widget.post.id) {
        unawaited(_load());
      }
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final CursorPage<CircleComment> page = await widget.controller.api
          .getCircleComments(widget.circle.id, widget.post.id);
      if (mounted) {
        setState(() {
          _comments = page.items;
          _nextCursor = page.nextCursor;
          _loading = false;
          _error = null;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _loadMore() async {
    final String? cursor = _nextCursor;
    if (cursor == null) {
      return;
    }
    try {
      final CursorPage<CircleComment> page = await widget.controller.api
          .getCircleComments(widget.circle.id, widget.post.id, cursor: cursor);
      if (mounted) {
        setState(() {
          _comments = <CircleComment>[..._comments, ...page.items];
          _nextCursor = page.nextCursor;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    }
  }

  Future<void> _send() async {
    final String body = _composer.text.trim();
    if (body.isEmpty || _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.controller.api.createCircleComment(
        widget.circle.id,
        widget.post.id,
        body,
      );
      _composer.clear();
      await _load();
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(CircleComment comment) async {
    setState(() => _busy = true);
    try {
      await widget.controller.api.deleteCircleComment(
        widget.circle.id,
        widget.post.id,
        comment.id,
      );
      await _load();
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _avatar(PublicUser user) => UserAvatar(
    repository: widget.controller.avatars,
    userId: user.id,
    avatarVersion: user.avatarVersion,
    displayName: user.displayName,
    radius: 16,
  );

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _composer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CirclePost post = widget.post;
    final TextTheme text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.circle.name)),
      body: Column(
        children: <Widget>[
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: <Widget>[
                Row(
                  children: <Widget>[
                    _avatar(post.author),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(post.author.displayName, style: text.titleSmall),
                          Text(
                            compactDateTime(post.createdAt),
                            style: text.labelSmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SelectableText(post.body, style: text.bodyLarge),
                const Divider(height: 28),
                Text('评论', style: text.titleSmall),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_comments.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('还没有评论'),
                  ),
                for (final CircleComment comment in _comments)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: _avatar(comment.author),
                    title: Text(comment.author.displayName),
                    subtitle: Text(comment.body),
                    trailing:
                        widget.circle.isMember &&
                            (comment.author.id == _me || _canManage)
                        ? IconButton(
                            tooltip: '删除评论',
                            onPressed: _busy ? null : () => _delete(comment),
                            icon: const Icon(Icons.delete_outline),
                          )
                        : Text(
                            compactDateTime(comment.createdAt),
                            style: text.labelSmall,
                          ),
                  ),
                if (_nextCursor != null)
                  Center(
                    child: TextButton(
                      onPressed: _loadMore,
                      child: const Text('更多评论'),
                    ),
                  ),
              ],
            ),
          ),
          if (widget.circle.isMember)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _composer,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 1000,
                        decoration: const InputDecoration(
                          hintText: '写评论',
                          counterText: '',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      tooltip: '发送',
                      onPressed: _busy ? null : _send,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
