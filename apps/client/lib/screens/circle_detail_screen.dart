import 'dart:async';

import 'package:flutter/material.dart';

import '../models/circle_models.dart';
import '../models/conversation_models.dart';
import '../models/friend_models.dart';
import '../models/realtime_models.dart';
import '../models/user_models.dart';
import '../services/api_client.dart';
import '../state/app_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';
import 'chat_screen.dart';
import 'circle_post_screen.dart';
import 'circles_screen.dart';

final class CircleDetailScreen extends StatefulWidget {
  const CircleDetailScreen({
    required this.controller,
    required this.circleId,
    this.initial,
    super.key,
  });

  final AppController controller;
  final String circleId;
  final CircleView? initial;

  @override
  State<CircleDetailScreen> createState() => _CircleDetailScreenState();
}

final class _CircleDetailScreenState extends State<CircleDetailScreen> {
  final TextEditingController _composer = TextEditingController();
  StreamSubscription<RealtimeEvent>? _subscription;
  CircleView? _circle;
  List<CircleMember> _members = const <CircleMember>[];
  List<CircleJoinRequestView> _requests = const <CircleJoinRequestView>[];
  List<CirclePost> _posts = const <CirclePost>[];
  String? _nextCursor;
  bool _loading = true;
  bool _busy = false;
  bool _loadingMore = false;
  String? _error;
  bool _gone = false;

  ApiClient get _api => widget.controller.api;
  String? get _me => widget.controller.session?.user.id;

  @override
  void initState() {
    super.initState();
    _circle = widget.initial;
    _subscription = widget.controller.realtime.events.listen((RealtimeEvent event) {
      if (event is CircleChangedNotification && event.circleId == widget.circleId) {
        unawaited(_load(silent: true));
      } else if (event is CirclePostsNotification &&
          event.circleId == widget.circleId) {
        unawaited(_loadPosts());
      }
    });
    unawaited(_load());
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = _circle == null;
        _error = null;
      });
    }
    try {
      final CircleView circle = await _api.getCircle(widget.circleId);
      List<CircleMember> members = const <CircleMember>[];
      List<CircleJoinRequestView> requests = const <CircleJoinRequestView>[];
      if (circle.isMember) {
        members = await _api.getCircleMembers(circle.id);
        if (circle.myRole!.canManage) {
          requests = await _api.getCircleJoinRequests(circle.id);
        }
      }
      if (!mounted) {
        return;
      }
      final bool becameMember = circle.isMember && !(_circle?.isMember ?? false);
      setState(() {
        _circle = circle;
        _members = members;
        _requests = requests;
        _loading = false;
        _gone = false;
      });
      if (circle.isMember && (becameMember || _posts.isEmpty)) {
        await _loadPosts();
      }
    } on ApiException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        if (error.statusCode == 404 || error.statusCode == 403) {
          _gone = true;
          _error = '圈子已解散，或你已不在这个私密圈子中';
        } else {
          _error = error.toString();
        }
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

  Future<void> _loadPosts() async {
    if (!(_circle?.isMember ?? false)) {
      return;
    }
    try {
      final CursorPage<CirclePost> page = await _api.getCirclePosts(widget.circleId);
      if (mounted) {
        setState(() {
          _posts = page.items;
          _nextCursor = page.nextCursor;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    }
  }

  Future<void> _loadMorePosts() async {
    final String? cursor = _nextCursor;
    if (cursor == null || _loadingMore) {
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final CursorPage<CirclePost> page =
          await _api.getCirclePosts(widget.circleId, cursor: cursor);
      if (mounted) {
        final Set<String> known = _posts.map((CirclePost post) => post.id).toSet();
        setState(() {
          _posts = <CirclePost>[
            ..._posts,
            ...page.items.where((CirclePost post) => !known.contains(post.id)),
          ];
          _nextCursor = page.nextCursor;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted && success != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(success)));
      }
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

  Future<void> _join() async {
    final CircleView circle = _circle!;
    String? message;
    if (circle.joinMode == CircleJoinMode.approval) {
      message = await askJoinMessage(context, circle);
      if (message == null) {
        return;
      }
    }
    await _run(() async {
      final CircleJoinResult result = await _api.joinCircle(circle.id, message: message);
      if (mounted && !result.joined) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已提交申请，等待圈主或管理员审核')),
        );
      }
      await _load(silent: true);
    });
  }

  Future<void> _publish() async {
    final String body = _composer.text.trim();
    if (body.isEmpty) {
      return;
    }
    await _run(() async {
      await _api.createCirclePost(widget.circleId, body);
      _composer.clear();
      await _loadPosts();
    });
  }

  Future<bool> _confirm(String title, String content, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _menu(String action) async {
    final CircleView circle = _circle!;
    switch (action) {
      case 'edit':
        final CircleView? updated = await showDialog<CircleView>(
          context: context,
          builder: (BuildContext context) => CircleEditDialog(
            controller: widget.controller,
            existing: circle,
          ),
        );
        if (updated != null && mounted) {
          setState(() => _circle = updated);
        }
      case 'invite':
        await _invite();
      case 'leave':
        if (await _confirm('退出圈子', '退出后将看不到群聊和帖子，再次加入也看不到之前的群聊消息。', '退出')) {
          await _run(() async {
            await _api.leaveCircle(circle.id);
            if (mounted) {
              Navigator.of(context).pop();
            }
          });
        }
      case 'dissolve':
        if (await _confirm(
          '解散圈子',
          '解散后，群聊消息、文件、帖子和评论会从服务器永久删除，无法恢复。',
          '解散',
        )) {
          await _run(() async {
            await _api.dissolveCircle(circle.id);
            if (mounted) {
              Navigator.of(context).pop();
            }
          });
        }
    }
  }

  Future<void> _invite() async {
    List<FriendEntry> friends;
    try {
      friends = await _api.getFriends();
    } on Object catch (error) {
      setState(() => _error = error.toString());
      return;
    }
    final Set<String> memberIds =
        _members.map((CircleMember member) => member.user.id).toSet();
    final List<FriendEntry> candidates = friends
        .where((FriendEntry friend) => !memberIds.contains(friend.user.id))
        .toList(growable: false);
    if (!mounted) {
      return;
    }
    final FriendEntry? chosen = await showModalBottomSheet<FriendEntry>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: candidates.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('所有好友都已在圈子里'),
              )
            : ListView(
                shrinkWrap: true,
                children: <Widget>[
                  const ListTile(title: Text('邀请好友直接加入')),
                  for (final FriendEntry friend in candidates)
                    ListTile(
                      leading: _avatar(friend.user),
                      title: Text(friend.displayName),
                      subtitle: Text('@${friend.user.username}'),
                      onTap: () => Navigator.pop(context, friend),
                    ),
                ],
              ),
      ),
    );
    if (chosen == null) {
      return;
    }
    await _run(
      () async {
        await _api.addCircleMember(widget.circleId, chosen.user.id);
        await _load(silent: true);
      },
      success: '已把 ${chosen.displayName} 加入圈子',
    );
  }

  void _openChat() {
    final CircleView circle = _circle!;
    final String? conversationId = circle.conversationId;
    if (conversationId == null) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatScreen(
          controller: widget.controller,
          conversation: ConversationView(
            id: conversationId,
            type: 'GROUP',
            otherUser: null,
            circle: ConversationCircle(
              id: circle.id,
              name: circle.name,
              memberCount: circle.memberCount,
              role: circle.myRole!.wireValue,
            ),
            lastMessage: null,
            createdAt: circle.createdAt,
            updatedAt: circle.updatedAt,
          ),
        ),
      ),
    );
  }

  void _openPost(CirclePost post) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CirclePostScreen(
          controller: widget.controller,
          circle: _circle!,
          post: post,
        ),
      ),
    );
  }

  Widget _avatar(PublicUser user, {double radius = 20}) => UserAvatar(
        repository: widget.controller.avatars,
        userId: user.id,
        avatarVersion: user.avatarVersion,
        displayName: user.displayName,
        radius: radius,
      );

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _composer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CircleView? circle = _circle;
    if (circle == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('圈子')),
        body: _loading
            ? const LoadingView(label: '正在加载圈子')
            : ErrorView(message: _error ?? '圈子不可用', onRetry: _load),
      );
    }
    if (_gone) {
      return Scaffold(
        appBar: AppBar(title: Text(circle.name)),
        body: EmptyView(icon: Icons.group_off_outlined, message: _error!),
      );
    }
    final CircleRole? role = circle.myRole;
    if (role == null) {
      return Scaffold(
        appBar: AppBar(title: Text(circle.name)),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            _infoCard(circle),
            const SizedBox(height: 16),
            if (_error != null)
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (circle.hasPendingRequest)
              const FilledButton(onPressed: null, child: Text('已提交申请，等待审核'))
            else
              FilledButton.icon(
                onPressed: _busy || circle.memberCount >= circle.maxMembers ? null : _join,
                icon: const Icon(Icons.group_add),
                label: Text(
                  circle.memberCount >= circle.maxMembers
                      ? '圈子已满'
                      : circle.joinMode == CircleJoinMode.open
                          ? '加入圈子'
                          : '申请加入',
                ),
              ),
            if (circle.joinRequestStatus == 'REJECTED')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('之前的申请未通过，可以再次申请。'),
              ),
          ],
        ),
      );
    }
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(circle.name),
          actions: <Widget>[
            IconButton(
              tooltip: '群聊',
              onPressed: _openChat,
              icon: const Icon(Icons.chat_bubble_outline),
            ),
            PopupMenuButton<String>(
              onSelected: _menu,
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                if (role.canManage) ...<PopupMenuEntry<String>>[
                  const PopupMenuItem<String>(value: 'edit', child: Text('编辑资料')),
                  const PopupMenuItem<String>(value: 'invite', child: Text('邀请好友')),
                ],
                if (role != CircleRole.owner)
                  const PopupMenuItem<String>(value: 'leave', child: Text('退出圈子')),
                if (role == CircleRole.owner)
                  const PopupMenuItem<String>(value: 'dissolve', child: Text('解散圈子')),
              ],
            ),
          ],
          bottom: TabBar(
            tabs: <Widget>[
              const Tab(text: '帖子'),
              Tab(
                child: Badge.count(
                  count: _requests.length,
                  isLabelVisible: _requests.isNotEmpty,
                  child: Text('成员 ${_members.length}'),
                ),
              ),
            ],
          ),
        ),
        body: Column(
          children: <Widget>[
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              MaterialBanner(
                content: Text(_error!),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => setState(() => _error = null),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            Expanded(
              child: TabBarView(
                children: <Widget>[
                  _postsTab(circle, role),
                  _membersTab(circle, role),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoCard(CircleView circle) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(circle.name, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              if (circle.description.isNotEmpty) Text(circle.description),
              const SizedBox(height: 8),
              Text(
                '${circle.memberCount}/${circle.maxMembers} 人 · '
                '${circle.visibility.label} · ${circle.joinMode.label}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );

  Widget _postsTab(CircleView circle, CircleRole role) => RefreshIndicator(
        onRefresh: _loadPosts,
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: <Widget>[
            _infoCard(circle),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    TextField(
                      controller: _composer,
                      minLines: 2,
                      maxLines: 6,
                      maxLength: 4000,
                      decoration: const InputDecoration(
                        hintText: '分享点什么…',
                        helperText: '帖子对圈内成员可见，不是端到端加密',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FilledButton.icon(
                      onPressed: _busy ? null : _publish,
                      icon: const Icon(Icons.send),
                      label: const Text('发布'),
                    ),
                  ],
                ),
              ),
            ),
            if (_posts.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: Text('还没有帖子')),
              ),
            for (final CirclePost post in _posts)
              Card(
                child: InkWell(
                  onTap: () => _openPost(post),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _avatar(post.author, radius: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(post.author.displayName),
                                  Text(
                                    compactDateTime(post.createdAt),
                                    style: Theme.of(context).textTheme.labelSmall,
                                  ),
                                ],
                              ),
                            ),
                            if (post.author.id == _me || role.canManage)
                              IconButton(
                                tooltip: '删除',
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        if (await _confirm('删除帖子', '帖子和它的评论都会被删除。', '删除')) {
                                          await _run(() async {
                                            await _api.deleteCirclePost(circle.id, post.id);
                                            await _loadPosts();
                                          });
                                        }
                                      },
                                icon: const Icon(Icons.delete_outline),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(post.body, maxLines: 8, overflow: TextOverflow.ellipsis),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () => _openPost(post),
                            icon: const Icon(Icons.mode_comment_outlined, size: 18),
                            label: Text('评论 ${post.commentCount}'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_nextCursor != null)
              Center(
                child: TextButton(
                  onPressed: _loadingMore ? null : _loadMorePosts,
                  child: Text(_loadingMore ? '正在加载…' : '加载更多'),
                ),
              ),
          ],
        ),
      );

  Widget _membersTab(CircleView circle, CircleRole role) => RefreshIndicator(
        onRefresh: () => _load(silent: true),
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: <Widget>[
            if (role.canManage) ...<Widget>[
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _invite,
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('邀请好友'),
                ),
              ),
              if (_requests.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Text('加入申请', style: Theme.of(context).textTheme.titleSmall),
                for (final CircleJoinRequestView request in _requests)
                  Card(
                    child: ListTile(
                      leading: _avatar(request.user),
                      title: Text(request.user.displayName),
                      subtitle: Text(
                        request.message.isEmpty ? '@${request.user.username}' : request.message,
                      ),
                      trailing: Wrap(
                        spacing: 4,
                        children: <Widget>[
                          IconButton(
                            tooltip: '拒绝',
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                      await _api.respondCircleJoinRequest(
                                        circle.id,
                                        request.id,
                                        approve: false,
                                      );
                                      await _load(silent: true);
                                    }),
                            icon: const Icon(Icons.close),
                          ),
                          IconButton.filledTonal(
                            tooltip: '同意',
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                      await _api.respondCircleJoinRequest(
                                        circle.id,
                                        request.id,
                                        approve: true,
                                      );
                                      await _load(silent: true);
                                    }),
                            icon: const Icon(Icons.check),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
            ],
            Text('成员（${_members.length}/${circle.maxMembers}）',
                style: Theme.of(context).textTheme.titleSmall),
            for (final CircleMember member in _members)
              ListTile(
                leading: _avatar(member.user),
                title: Text(member.user.displayName),
                subtitle: Text('@${member.user.username}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (member.role != CircleRole.member)
                      Chip(label: Text(member.role.label)),
                    if (_canActOn(role, member))
                      PopupMenuButton<String>(
                        onSelected: (String action) => _memberAction(circle, member, action),
                        itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                          if (role == CircleRole.owner && member.role == CircleRole.member)
                            const PopupMenuItem<String>(value: 'admin', child: Text('设为管理员')),
                          if (role == CircleRole.owner && member.role == CircleRole.admin)
                            const PopupMenuItem<String>(value: 'member', child: Text('取消管理员')),
                          const PopupMenuItem<String>(value: 'remove', child: Text('移出圈子')),
                        ],
                      ),
                  ],
                ),
              ),
          ],
        ),
      );

  bool _canActOn(CircleRole myRole, CircleMember member) {
    if (member.user.id == _me || member.role == CircleRole.owner) {
      return false;
    }
    if (myRole == CircleRole.owner) {
      return true;
    }
    return myRole == CircleRole.admin && member.role == CircleRole.member;
  }

  Future<void> _memberAction(
    CircleView circle,
    CircleMember member,
    String action,
  ) async {
    switch (action) {
      case 'admin':
      case 'member':
        await _run(() async {
          await _api.setCircleMemberRole(
            circle.id,
            member.user.id,
            action == 'admin' ? CircleRole.admin : CircleRole.member,
          );
          await _load(silent: true);
        });
      case 'remove':
        if (await _confirm(
          '移出成员',
          '确定把 ${member.user.displayName} 移出圈子？',
          '移出',
        )) {
          await _run(() async {
            await _api.removeCircleMember(circle.id, member.user.id);
            await _load(silent: true);
          });
        }
    }
  }
}
