import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../models/short_video_models.dart';
import '../services/api_client.dart';
import '../services/short_video_upload.dart';

final class ShortVideoUploadSheet extends StatefulWidget {
  const ShortVideoUploadSheet({required this.api, super.key});

  final ApiClient api;

  @override
  State<ShortVideoUploadSheet> createState() => _ShortVideoUploadSheetState();
}

final class _ShortVideoUploadSheetState extends State<ShortVideoUploadSheet> {
  static const int _maxBytes = 1024 * 1024 * 1024;

  final TextEditingController _caption = TextEditingController();
  final TextEditingController _tags = TextEditingController();
  final GlobalKey<FormState> _form = GlobalKey<FormState>();
  ShortVideoUpload? _video;
  String? _requestId;
  String? _error;
  bool _picking = false;
  bool _uploading = false;
  int _progress = 0;

  @override
  void dispose() {
    _caption.dispose();
    _tags.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final ShortVideoUpload? video = await ShortVideoUpload.pick();
      if (!mounted || video == null) return;
      final bool validSize = video.size > 0 && video.size <= _maxBytes;
      setState(() {
        _video = validSize ? video : null;
        _requestId = validSize ? const Uuid().v4() : null;
        if (!validSize) {
          _error = video.size == 0 ? '视频文件为空' : '视频大小上限为 1 GB';
        }
      });
    } on Object {
      if (mounted) {
        setState(() => _error = '无法读取所选视频');
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _upload() async {
    final ShortVideoUpload? video = _video;
    if (video == null || !_form.currentState!.validate()) return;
    setState(() {
      _uploading = true;
      _progress = 0;
      _error = null;
    });
    try {
      await widget.api.uploadShortVideo(
        id: _requestId!,
        video: video,
        caption: _caption.text.trim(),
        tags: _tags.text.trim(),
        onProgress: (fraction) {
          final int percent = (100 * fraction).clamp(0, 100).floor();
          if (mounted && percent != _progress) {
            setState(() => _progress = percent);
          }
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return PopScope(
      canPop: !_uploading,
      child: _SheetPadding(
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('发布短视频', style: theme.textTheme.titleLarge),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: _uploading
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _picking || _uploading ? null : _pick,
                  icon: const Icon(Icons.video_file_outlined),
                  label: Text(
                    _video?.name ?? '选择视频',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(height: 6),
                const Text('MP4 或 MOV，最长 3 分钟，最大 1 GB。发布后，登录用户可以看到。'),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _caption,
                  enabled: !_uploading,
                  maxLength: 200,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: '视频标题'),
                  validator: (value) =>
                      value!.trim().isEmpty ? '请填写视频标题' : null,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _tags,
                  enabled: !_uploading,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: '标签（选填）',
                    hintText: '用逗号分隔，最多 8 个标签',
                  ),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                if (_uploading)
                  LinearProgressIndicator(
                    value: _progress < 100 ? _progress / 100 : null,
                    semanticsLabel: '上传进度',
                  ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: _video == null || _picking || _uploading
                      ? null
                      : _upload,
                  child: Text(
                    !_uploading
                        ? '发布'
                        : _progress < 100
                        ? '上传中 $_progress%'
                        : '正在发布…',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class ShortVideoCommentsSheet extends StatefulWidget {
  const ShortVideoCommentsSheet({
    required this.api,
    required this.videoId,
    required this.onPosted,
    super.key,
  });

  final ApiClient api;
  final String videoId;
  final VoidCallback onPosted;

  @override
  State<ShortVideoCommentsSheet> createState() =>
      _ShortVideoCommentsSheetState();
}

final class _ShortVideoCommentsSheetState
    extends State<ShortVideoCommentsSheet> {
  final TextEditingController _input = TextEditingController();
  final List<ShortVideoComment> _comments = <ShortVideoComment>[];
  int? _nextOffset = 0;
  bool _loading = false;
  bool _sending = false;
  String? _loadError;
  String? _sendError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final int? offset = _nextOffset;
    if (_loading || offset == null) return;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final page = await widget.api.getShortVideoComments(
        widget.videoId,
        offset,
      );
      if (!mounted) return;
      setState(() {
        final Set<String> seen = _comments.map((comment) => comment.id).toSet();
        _comments.addAll(page.items.where((comment) => seen.add(comment.id)));
        _nextOffset = page.nextOffset;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final String body = _input.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      final ShortVideoComment posted = await widget.api.addShortVideoComment(
        widget.videoId,
        body,
      );
      widget.onPosted();
      if (!mounted) return;
      setState(() {
        if (!_comments.any((comment) => comment.id == posted.id)) {
          _comments.insert(0, posted);
        }
        _input.clear();
      });
    } on Object catch (error) {
      if (mounted) setState(() => _sendError = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return _SheetPadding(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.58,
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(child: Text('评论', style: theme.textTheme.titleLarge)),
                IconButton(
                  tooltip: '关闭评论',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Expanded(
              child: ListView(
                children: <Widget>[
                  if (_comments.isEmpty && !_loading && _loadError == null)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('还没有评论')),
                    ),
                  for (final ShortVideoComment comment in _comments)
                    ListTile(
                      title: Text(comment.authorName),
                      subtitle: Text(comment.body),
                    ),
                  if (_loadError != null)
                    Text(
                      _loadError!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  if (_loading)
                    const Center(child: CircularProgressIndicator())
                  else if (_nextOffset != null)
                    TextButton(
                      onPressed: _load,
                      child: Text(_loadError == null ? '加载更多评论' : '重试'),
                    ),
                ],
              ),
            ),
            if (_sendError != null)
              Text(
                _sendError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _input,
                    enabled: !_sending,
                    maxLength: 500,
                    decoration: const InputDecoration(hintText: '写评论…'),
                  ),
                ),
                IconButton(
                  tooltip: '发送评论',
                  onPressed: _sending ? null : _send,
                  icon: const Icon(Icons.send_outlined),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

final class _SheetPadding extends StatelessWidget {
  const _SheetPadding({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        12 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: child,
    ),
  );
}
