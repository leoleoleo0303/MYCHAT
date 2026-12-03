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
  List<CirclePost> _posts = const <CirclePost>[];
  final Map<String, Future<String>> _openedPosts = <String, Future<String>>{};
  int _feedLevel = 0;
  int? _publishLevel;
  int _circleLoad = 0;
  int _postLoad = 0;
  String? _nextCursor;
  bool _loading = true;
  bool _busy = false;
  bool _loadingMore = false;
  bool _loadingPosts = false;
  String? _error;
  bool _gone = false;

  ApiClient get _api => widget.controller.api;
  String? get _me => widget.controller.session?.user.id;

  @override
  void initState() {
    super.initState();
    _circle = widget.initial;
    _subscription = widget.controller.realtime.events.listen((
      RealtimeEvent event,
    ) {
      if (event is RealtimeConnected ||
          event is CircleChangedNotification &&
              event.circleId == widget.circleId) {
        if (!mounted) return;
        if (_feedLevel > 0) {
          setState(() {
            _openedPosts.clear();
            _posts = const <CirclePost>[];
            _nextCursor = null;
            _postLoad++;
          });
        }
        unawaited(_load(silent: true));
      } else if (event is CirclePostsNotification &&
          event.circleId == widget.circleId) {
        unawaited(_loadPosts());
      }
    });
    unawaited(_load());
  }

  Future<void> _load({bool silent = false}) async {
    final int request = ++_circleLoad;
    if (!silent) {
      setState(() {
        _loading = _circle == null;
        _error = null;
      });
    }
    try {
      final CircleView circle = await _api.getCircle(widget.circleId);
      List<CircleMember> members = const <CircleMember>[];
      if (circle.isMember) {
        members = await _api.getCircleMembers(circle.id);
      }
      if (!mounted || request != _circleLoad) {
        return;
      }
      setState(() {
        if (!circle.isMember || _feedLevel > circle.myAccessLevel) {
          _feedLevel = 0;
          _posts = const <CirclePost>[];
          _openedPosts.clear();
          _nextCursor = null;
        }
        _circle = circle;
        _members = members;
        _loading = false;
        _gone = false;
        _error = null;
      });
      await _loadPosts();
    } on ApiException catch (error) {
      if (!mounted || request != _circleLoad) {
        return;
      }
      setState(() {
        _loading = false;
        if (error.statusCode == 404 || error.statusCode == 403) {
          _gone = true;
          _postLoad++;
          _posts = const <CirclePost>[];
          _openedPosts.clear();
          _error = '圈子已解散，或你已不在这个私密圈子中';
        } else {
          _error = error.toString();
        }
      });
    } on Object catch (error) {
      if (mounted && request == _circleLoad) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _loadPosts() async {
    if (!mounted || _circle == null || _gone) return;
    final int request = ++_postLoad;
    final int level = _feedLevel;
    setState(() {
      _loadingPosts = true;
      _loadingMore = false;
    });
    try {
      final CursorPage<CirclePost> page = await _api.getCirclePosts(
        widget.circleId,
        level: level,
      );
      if (mounted && request == _postLoad) {
        setState(() {
          _posts = page.items;
          _nextCursor = page.nextCursor;
          _openedPosts.removeWhere(
            (id, _) => !_posts.any((post) => post.id == id),
          );
        });
      }
    } on Object catch (error) {
      if (mounted && request == _postLoad) {
        setState(() {
          if (error is ApiException &&
              (error.statusCode == 403 || error.statusCode == 404)) {
            _posts = const <CirclePost>[];
            _openedPosts.clear();
            _nextCursor = null;
          }
          _error = error.toString();
        });
      }
    } finally {
      if (mounted && request == _postLoad)
        setState(() => _loadingPosts = false);
    }
  }

  void _selectFeedLevel(int level) {
    if (level == _feedLevel) return;
    setState(() {
      _feedLevel = level;
      _posts = const <CirclePost>[];
      _openedPosts.clear();
      _nextCursor = null;
      _error = null;
    });
    unawaited(_loadPosts());
  }

  Future<void> _loadMorePosts() async {
    final String? cursor = _nextCursor;
    if (cursor == null || _loadingMore || _loadingPosts) {
      return;
    }
    setState(() => _loadingMore = true);
    final int request = _postLoad;
    try {
      final CursorPage<CirclePost> page = await _api.getCirclePosts(
        widget.circleId,
        cursor: cursor,
        level: _feedLevel,
      );
      if (mounted && request == _postLoad) {
        final Set<String> known = _posts
            .map((CirclePost post) => post.id)
            .toSet();
        setState(() {
          _posts = <CirclePost>[
            ..._posts,
            ...page.items.where((CirclePost post) => !known.contains(post.id)),
          ];
          _nextCursor = page.nextCursor;
        });
      }
    } on Object catch (error) {
      if (mounted && request == _postLoad) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && request == _postLoad) {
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(success)));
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
    await _run(() async {
      final CircleJoinResult result = await _api.joinCircle(circle.id);
      if (!result.joined) throw StateError('暂时无法直接加入此圈子');
      if (mounted) await _load(silent: true);
    });
  }

  Future<void> _publish() async {
    final String body = _composer.text.trim();
    final int? level = _publishLevel;
    if (body.isEmpty || level == null) {
      return;
    }
    await _run(() async {
      await widget.controller.messages.sendCirclePost(
        circleId: widget.circleId,
        level: level,
        text: body,
      );
      if (!mounted) return;
      _composer.clear();
      setState(() => _publishLevel = null);
      if (level != _feedLevel && level <= (_circle?.myAccessLevel ?? 0)) {
        _selectFeedLevel(level);
      } else if (level == _feedLevel) {
        await _loadPosts();
      }
    }, success: '消息已发送');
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
          builder: (BuildContext context) =>
              CircleEditDialog(controller: widget.controller, existing: circle),
        );
        if (updated != null && mounted) {
          setState(() => _circle = updated);
        }
      case 'invite':
        await _invite();
      case 'leave':
        if (await _confirm('退出圈子', '退出后将失去群聊和圈内消息的访问权限。', '退出')) {
          await _run(() async {
            await _api.leaveCircle(circle.id);
            if (mounted) {
              Navigator.of(context).pop();
            }
          });
        }
      case 'dissolve':
        if (await _confirm('解散圈子', '解散后，群聊消息、文件、帖子和评论会从服务器永久删除，无法恢复。', '解散')) {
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
    final Set<String> memberIds = _members
        .map((CircleMember member) => member.user.id)
        .toSet();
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
    await _run(() async {
      await _api.addCircleMember(widget.circleId, chosen.user.id);
      await _load(silent: true);
    }, success: '已把 ${chosen.displayName} 加入圈子');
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
        body: _postsTab(circle, null),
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
                  const PopupMenuItem<String>(
                    value: 'edit',
                    child: Text('编辑资料'),
                  ),
                  const PopupMenuItem<String>(
                    value: 'invite',
                    child: Text('邀请好友'),
                  ),
                ],
                if (role != CircleRole.owner)
                  const PopupMenuItem<String>(
                    value: 'leave',
                    child: Text('退出圈子'),
                  ),
                if (role == CircleRole.owner)
                  const PopupMenuItem<String>(
                    value: 'dissolve',
                    child: Text('解散圈子'),
                  ),
              ],
            ),
          ],
          bottom: TabBar(
            tabs: <Widget>[
              const Tab(text: '消息'),
              Tab(text: '成员 ${_members.length}'),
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
            '${circle.visibility.label}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );

  Widget _postsTab(CircleView circle, CircleRole? role) => RefreshIndicator(
    onRefresh: _loadPosts,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        _infoCard(circle),
        if (role == null) ...<Widget>[
          FilledButton.icon(
            onPressed: _busy || circle.memberCount >= circle.maxMembers
                ? null
                : _join,
            icon: const Icon(Icons.group_add),
            label: Text(
              circle.memberCount >= circle.maxMembers ? '圈子已满' : '加入圈子',
            ),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ] else
          _postComposer(circle),
        if (circle.myAccessLevel > 0)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(
              spacing: 8,
              children: <Widget>[
                for (int level = 0; level <= circle.myAccessLevel; level++)
                  ChoiceChip(
                    label: Text(circleMessageLevels[level]),
                    selected: _feedLevel == level,
                    onSelected: (_) => _selectFeedLevel(level),
                  ),
              ],
            ),
          ),
        if (_loadingPosts && _posts.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_posts.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(_feedLevel == 0 ? '还没有公开消息' : '此设备暂无本级消息'),
            ),
          ),
        for (final CirclePost post in _posts) _postCard(circle, role, post),
        if (_nextCursor != null)
          Center(
            child: TextButton(
              onPressed: _loadingPosts || _loadingMore ? null : _loadMorePosts,
              child: Text(_loadingMore ? '正在加载…' : '加载更多'),
            ),
          ),
      ],
    ),
  );

  Widget _postComposer(CircleView circle) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: DropdownButton<int>(
              value: _publishLevel,
              hint: const Text('选择可见范围'),
              onChanged: _busy
                  ? null
                  : (int? level) {
                      if (level != null) setState(() => _publishLevel = level);
                    },
              items: <DropdownMenuItem<int>>[
                for (int level = 0; level < circleMessageLevels.length; level++)
                  DropdownMenuItem(
                    value: level,
                    child: Text(circleMessageLevels[level]),
                  ),
              ],
            ),
          ),
          TextField(
            controller: _composer,
            enabled: !_busy,
            minLines: 2,
            maxLines: 6,
            maxLength: 4000,
            decoration: InputDecoration(
              hintText: '写圈子消息…',
              helperMaxLines: 2,
              helperText: _publishLevel == null
                  ? null
                  : _publishLevel! > 0
                  ? '已获本级权限的设备可以解密'
                  : circle.visibility == CircleVisibility.public
                  ? '所有登录用户可见'
                  : '圈内成员可见',
            ),
          ),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: _busy || _publishLevel == null ? null : _publish,
            icon: const Icon(Icons.send),
            label: const Text('发送'),
          ),
        ],
      ),
    ),
  );

  Widget _postCard(
    CircleView circle,
    CircleRole? role,
    CirclePost post,
  ) => Card(
    child: InkWell(
      onTap: post.encrypted ? null : () => _openPost(post),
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
                if (role != null && (post.author.id == _me || role.canManage))
                  IconButton(
                    tooltip: '删除',
                    onPressed: _busy
                        ? null
                        : () async {
                            if (await _confirm('删除消息', '确定删除这条消息？', '删除') &&
                                mounted) {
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
            if (post.encrypted)
              _encryptedMessage(post)
            else ...<Widget>[
              Text(post.body, maxLines: 8, overflow: TextOverflow.ellipsis),
              if (post.accessLevel == null) const Text('仅圈内可见'),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _openPost(post),
                  icon: const Icon(Icons.mode_comment_outlined, size: 18),
                  label: Text('评论 ${post.commentCount}'),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _encryptedMessage(CirclePost post) {
    final Future<String>? content = _openedPosts[post.id];
    if (content == null) {
      return TextButton.icon(
        onPressed: () => setState(() {
          _openedPosts[post.id] = widget.controller.messages.decryptCirclePost(
            post,
          );
        }),
        icon: const Icon(Icons.lock_open_outlined),
        label: const Text('解密消息'),
      );
    }
    return FutureBuilder<String>(
      future: content,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Text('此设备无法解密这条消息');
        if (!snapshot.hasData) return const LinearProgressIndicator();
        return SelectableText(snapshot.data!);
      },
    );
  }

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
          const SizedBox(height: 12),
        ],
        Text(
          '成员（${_members.length}/${circle.maxMembers}）',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        for (final CircleMember member in _members)
          ListTile(
              onTap: !_busy &&
                      _canActOn(role, member) &&
                      (role == CircleRole.owner ||
                          (member.accessLevel ?? 0) <= circle.myAccessLevel)
                  ? () => _memberAction(circle, member, 'level')
                  : null,
            leading: _avatar(member.user),
            title: Text(member.user.displayName),
            subtitle: Text(
              '@${member.user.username}'
              '${member.accessLevel == null ? '' : ' · ${circleMessageLevels[member.accessLevel!]}'}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (member.role != CircleRole.member)
                  Chip(label: Text(member.role.label)),
                if (_canActOn(role, member))
                  PopupMenuButton<String>(
                    onSelected: (String action) =>
                        _memberAction(circle, member, action),
                    itemBuilder: (BuildContext context) =>
                        <PopupMenuEntry<String>>[
                          if (role == CircleRole.owner ||
                              (member.accessLevel ?? 0) <= circle.myAccessLevel)
                            const PopupMenuItem<String>(
                              value: 'level',
                              child: Text('设置解密等级'),
                            ),
                          if (role == CircleRole.owner &&
                              member.role == CircleRole.member)
                            const PopupMenuItem<String>(
                              value: 'admin',
                              child: Text('设为管理员'),
                            ),
                          if (role == CircleRole.owner &&
                              member.role == CircleRole.admin)
                            const PopupMenuItem<String>(
                              value: 'member',
                              child: Text('取消管理员'),
                            ),
                          const PopupMenuItem<String>(
                            value: 'remove',
                            child: Text('移出圈子'),
                          ),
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
      case 'level':
        await _run(() async {
          final int? level = await pickCircleAccessLevel(
            context,
            memberName: member.user.displayName,
            currentLevel: member.accessLevel ?? 0,
            maxLevel: circle.myAccessLevel,
          );
          if (level == null || !mounted) return;
          await _api.setCircleMemberAccessLevel(
            circle.id,
            member.user.id,
            level,
          );
          if (mounted) await _load(silent: true);
        });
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

Future<int?> pickCircleAccessLevel(
  BuildContext context, {
  required String memberName,
  required int currentLevel,
  required int maxLevel,
}) => showDialog<int>(
  context: context,
  builder: (dialogContext) => SimpleDialog(
    title: Text('设置 $memberName 的解密等级'),
    children: <Widget>[
      for (int level = 0; level <= maxLevel; level++)
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialogContext, level),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(level == 0 ? '仅公开消息' : circleMessageLevels[level]),
              ),
              if (level == currentLevel) const Icon(Icons.check),
            ],
          ),
        ),
      SimpleDialogOption(
        onPressed: () => Navigator.pop(dialogContext),
        child: const Text('取消'),
      ),
    ],
  ),
);
