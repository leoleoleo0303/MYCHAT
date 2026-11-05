import 'dart:async';

import 'package:flutter/material.dart';

import '../models/circle_models.dart';
import '../models/realtime_models.dart';
import '../state/app_controller.dart';
import '../widgets/common_widgets.dart';
import 'circle_detail_screen.dart';

final class CirclesScreen extends StatefulWidget {
  const CirclesScreen({required this.controller, super.key});

  final AppController controller;

  @override
  State<CirclesScreen> createState() => _CirclesScreenState();
}

final class _CirclesScreenState extends State<CirclesScreen> {
  final TextEditingController _query = TextEditingController();
  StreamSubscription<RealtimeEvent>? _subscription;
  List<CircleView> _mine = const <CircleView>[];
  List<CircleView> _discover = const <CircleView>[];
  bool _loading = true;
  bool _searching = false;
  final Set<String> _joining = <String>{};
  String? _error;
  String _activeQuery = '';

  @override
  void initState() {
    super.initState();
    _subscription = widget.controller.realtime.events.listen((RealtimeEvent event) {
      if (event is CircleChangedNotification) {
        unawaited(_load(silent: true));
      }
    });
    unawaited(_load());
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final List<Object> results = await Future.wait<Object>(<Future<Object>>[
        widget.controller.api.getMyCircles(),
        widget.controller.api.searchCircles(_activeQuery),
      ]);
      if (!mounted) {
        return;
      }
      setState(() {
        _mine = results[0] as List<CircleView>;
        _discover = results[1] as List<CircleView>;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _activeQuery = _query.text.trim();
    });
    try {
      final List<CircleView> found =
          await widget.controller.api.searchCircles(_activeQuery);
      if (mounted) {
        setState(() => _discover = found);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _searching = false);
      }
    }
  }

  Future<void> _create() async {
    final CircleView? created = await showDialog<CircleView>(
      context: context,
      builder: (BuildContext context) =>
          CircleEditDialog(controller: widget.controller),
    );
    if (created != null && mounted) {
      await _load(silent: true);
      if (mounted) {
        _open(created);
      }
    }
  }

  Future<void> _join(CircleView circle) async {
    String? message;
    if (circle.joinMode == CircleJoinMode.approval) {
      message = await askJoinMessage(context, circle);
      if (message == null) {
        return;
      }
    }
    setState(() => _joining.add(circle.id));
    try {
      final CircleJoinResult result =
          await widget.controller.api.joinCircle(circle.id, message: message);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.joined ? '已加入“${circle.name}”' : '已提交申请，等待圈主或管理员审核'),
        ),
      );
      await _load(silent: true);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() => _joining.remove(circle.id));
      }
    }
  }

  void _open(CircleView circle) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CircleDetailScreen(
          controller: widget.controller,
          circleId: circle.id,
          initial: circle,
        ),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const LoadingView(label: '正在加载圈子');
    }
    if (_error != null && _mine.isEmpty && _discover.isEmpty) {
      return ErrorView(message: _error!, onRetry: _load);
    }
    final TextTheme text = Theme.of(context).textTheme;
    final Set<String> mineIds = _mine.map((CircleView circle) => circle.id).toSet();
    final List<CircleView> discover = _discover
        .where((CircleView circle) => !mineIds.contains(circle.id))
        .toList(growable: false);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _query,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(
                    hintText: '搜索公开圈子',
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: _searching
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _create,
                icon: const Icon(Icons.add),
                label: const Text('创建'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text('我的圈子（${_mine.length}）', style: text.titleSmall),
          const SizedBox(height: 6),
          if (_mine.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('还没有加入圈子。搜索感兴趣的公开圈子，或自己创建一个。'),
            ),
          for (final CircleView circle in _mine)
            Card(
              child: ListTile(
                onTap: () => _open(circle),
                leading: Badge.count(
                  count: circle.pendingRequestCount,
                  isLabelVisible: circle.pendingRequestCount > 0,
                  child: const CircleAvatar(child: Icon(Icons.groups_outlined)),
                ),
                title: Text(circle.name),
                subtitle: Text(
                  '${circle.memberCount} 人 · ${circle.myRole!.label} · ${circle.visibility.label}',
                ),
                trailing: const Icon(Icons.chevron_right),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            _activeQuery.isEmpty ? '发现公开圈子' : '搜索“$_activeQuery”',
            style: text.titleSmall,
          ),
          const SizedBox(height: 6),
          if (discover.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('没有找到其他公开圈子'),
            ),
          for (final CircleView circle in discover)
            Card(
              child: ListTile(
                onTap: () => _open(circle),
                leading: const CircleAvatar(child: Icon(Icons.travel_explore)),
                title: Text(circle.name),
                subtitle: Text(
                  <String>[
                    if (circle.description.isNotEmpty) circle.description,
                    '${circle.memberCount}/${circle.maxMembers} 人 · ${circle.joinMode.label}',
                  ].join('\n'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                isThreeLine: circle.description.isNotEmpty,
                trailing: _joinButton(circle),
              ),
            ),
        ],
      ),
    );
  }

  Widget _joinButton(CircleView circle) {
    if (circle.hasPendingRequest) {
      return const Chip(label: Text('已申请'));
    }
    final bool busy = _joining.contains(circle.id);
    final bool full = circle.memberCount >= circle.maxMembers;
    return FilledButton.tonal(
      onPressed: busy || full ? null : () => _join(circle),
      child: Text(
        full
            ? '已满'
            : circle.joinMode == CircleJoinMode.open
                ? '加入'
                : '申请',
      ),
    );
  }
}

/// Returns the optional application message, or null if cancelled.
Future<String?> askJoinMessage(BuildContext context, CircleView circle) async {
  final TextEditingController editor = TextEditingController();
  final String? value = await showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text('申请加入“${circle.name}”'),
      content: TextField(
        controller: editor,
        autofocus: true,
        maxLength: 200,
        decoration: const InputDecoration(
          hintText: '给圈主的留言（可选）',
          border: OutlineInputBorder(),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, editor.text.trim()),
          child: const Text('提交申请'),
        ),
      ],
    ),
  );
  editor.dispose();
  return value;
}

/// Create (when [existing] is null) or edit a circle.
final class CircleEditDialog extends StatefulWidget {
  const CircleEditDialog({required this.controller, this.existing, super.key});

  final AppController controller;
  final CircleView? existing;

  @override
  State<CircleEditDialog> createState() => _CircleEditDialogState();
}

final class _CircleEditDialogState extends State<CircleEditDialog> {
  final GlobalKey<FormState> _form = GlobalKey<FormState>();
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _description =
      TextEditingController(text: widget.existing?.description ?? '');
  late CircleVisibility _visibility =
      widget.existing?.visibility ?? CircleVisibility.public;
  late CircleJoinMode _joinMode =
      widget.existing?.joinMode ?? CircleJoinMode.open;
  bool _saving = false;
  String? _error;

  Future<void> _submit() async {
    if (!(_form.currentState?.validate() ?? false)) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final CircleView? existing = widget.existing;
      final CircleView result = existing == null
          ? await widget.controller.api.createCircle(
              name: _name.text,
              description: _description.text,
              visibility: _visibility,
              joinMode: _joinMode,
            )
          : await widget.controller.api.updateCircle(
              existing.id,
              name: _name.text,
              description: _description.text,
              visibility: _visibility,
              joinMode: _joinMode,
            );
      if (mounted) {
        Navigator.pop(context, result);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.existing == null ? '创建圈子' : '编辑圈子'),
        content: SizedBox(
          width: 420,
          child: Form(
            key: _form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextFormField(
                    controller: _name,
                    maxLength: 40,
                    decoration: const InputDecoration(
                      labelText: '圈子名称',
                      border: OutlineInputBorder(),
                    ),
                    validator: (String? value) =>
                        value == null || value.trim().isEmpty ? '请填写名称' : null,
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _description,
                    maxLength: 300,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: '简介（可选）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text('谁能找到'),
                  const SizedBox(height: 6),
                  SegmentedButton<CircleVisibility>(
                    segments: const <ButtonSegment<CircleVisibility>>[
                      ButtonSegment<CircleVisibility>(
                        value: CircleVisibility.public,
                        label: Text('公开，可搜索'),
                      ),
                      ButtonSegment<CircleVisibility>(
                        value: CircleVisibility.private,
                        label: Text('私密，仅邀请'),
                      ),
                    ],
                    selected: <CircleVisibility>{_visibility},
                    onSelectionChanged: (Set<CircleVisibility> value) =>
                        setState(() => _visibility = value.single),
                  ),
                  if (_visibility == CircleVisibility.public) ...<Widget>[
                    const SizedBox(height: 12),
                    const Text('加入方式'),
                    const SizedBox(height: 6),
                    SegmentedButton<CircleJoinMode>(
                      segments: const <ButtonSegment<CircleJoinMode>>[
                        ButtonSegment<CircleJoinMode>(
                          value: CircleJoinMode.open,
                          label: Text('直接加入'),
                        ),
                        ButtonSegment<CircleJoinMode>(
                          value: CircleJoinMode.approval,
                          label: Text('需要审核'),
                        ),
                      ],
                      selected: <CircleJoinMode>{_joinMode},
                      onSelectionChanged: (Set<CircleJoinMode> value) =>
                          setState(() => _joinMode = value.single),
                    ),
                  ] else
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('私密圈子不会出现在搜索中，只能由圈主或管理员把好友拉进来。'),
                    ),
                  const SizedBox(height: 8),
                  const Text(
                    '群聊消息端到端加密，最多 200 人；新成员看不到加入前的群聊消息。'
                    '圈子帖子和评论不是端到端加密，服务器可以看到。',
                    style: TextStyle(fontSize: 12),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _error!,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _saving ? null : _submit,
            child: Text(widget.existing == null ? '创建' : '保存'),
          ),
        ],
      );
}
