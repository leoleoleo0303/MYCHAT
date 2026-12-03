import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_config.dart';
import '../models/conversation_models.dart';
import '../models/friend_models.dart';
import '../models/realtime_models.dart';
import '../models/user_models.dart';
import '../services/friend_invite_qr.dart';
import '../state/app_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';
import 'conversations_screen.dart';
import 'qr_scanner_screen.dart';

final class FriendsScreen extends StatefulWidget {
  const FriendsScreen({
    required this.controller,
    required this.onOpenConversation,
    super.key,
  });

  final AppController controller;
  final OpenConversation onOpenConversation;

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

final class _FriendsScreenState extends State<FriendsScreen> {
  final TextEditingController _query = TextEditingController();
  List<FriendEntry> _friends = const <FriendEntry>[];
  List<FriendRequest> _inbox = const <FriendRequest>[];
  List<FriendRequest> _outbox = const <FriendRequest>[];
  List<PublicUser> _results = const <PublicUser>[];
  bool _loading = true;
  bool _acting = false;
  String? _error;

  StreamSubscription<RealtimeEvent>? _subscription;

  @override
  void initState() {
    super.initState();
    // New requests, acceptances and removals arrive without a manual refresh.
    _subscription = widget.controller.realtime.events.listen((RealtimeEvent event) {
      if ((event is FriendsChangedNotification || event is RealtimeConnected) &&
          mounted) {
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
      final List<FriendEntry> friends =
          await widget.controller.api.getFriends();
      final List<FriendRequest> inbox =
          await widget.controller.api.getFriendInbox();
      final List<FriendRequest> outbox =
          await widget.controller.api.getFriendOutbox();
      if (!mounted) {
        return;
      }
      setState(() {
        _friends = friends;
        _inbox = inbox;
        _outbox = outbox;
        _loading = false;
      });
    } on Object catch (exception) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = exception.toString();
      });
    }
  }

  Future<void> _search() async {
    final String query = _query.text.trim();
    if (query.isEmpty) {
      setState(() => _results = const <PublicUser>[]);
      return;
    }
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      final List<PublicUser> value =
          await widget.controller.api.searchUsers(query);
      if (!mounted) {
        return;
      }
      setState(() => _results = value);
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_acting) {
      return;
    }
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await action();
      widget.controller.notifyDomainChanged();
      if (!mounted) {
        return;
      }
      await _load();
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Future<String?> _pasteInvite() async {
    final TextEditingController editor = TextEditingController();
    final ClipboardData? clipboard =
        await Clipboard.getData(Clipboard.kTextPlain);
    final String? clipText = clipboard?.text?.trim();
    if (clipText != null && clipText.startsWith('mywechat://friend-invite')) {
      editor.text = clipText;
    }
    if (!mounted) {
      editor.dispose();
      return null;
    }
    final String? token = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) =>
              AlertDialog(
            title: const Text('通过邀请链接添加好友'),
            content: TextField(
              controller: editor,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '邀请链接',
                hintText: 'mywechat://friend-invite?token=…',
                errorText: error,
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  try {
                    Navigator.pop(
                      dialogContext,
                      FriendInviteQrParser.parseToken(editor.text.trim()),
                    );
                  } on FormatException {
                    setDialogState(() => error = '不是有效的好友邀请链接');
                  }
                },
                child: const Text('添加'),
              ),
            ],
          ),
        );
      },
    );
    editor.dispose();
    return token;
  }

  Future<void> _scanInvite() async {
    if (_acting) {
      return;
    }
    final String? token;
    if (AppConfig.supportsQrScanner) {
      token = await Navigator.of(context).push<String>(
        MaterialPageRoute<String>(
          builder: (BuildContext context) => const QrScannerScreen(),
        ),
      );
    } else {
      token = await _pasteInvite();
    }
    if (token == null || !mounted) {
      return;
    }
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      final FriendEntry friend =
          await widget.controller.api.redeemFriendInvite(token);
      widget.controller.notifyDomainChanged();
      if (!mounted) {
        return;
      }
      await _load();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已和 ${friend.displayName} 成为好友')),
      );
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Future<void> _editRemark(FriendEntry friend) async {
    final TextEditingController editor = TextEditingController(
      text: friend.remark ?? '',
    );
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text('设置 ${friend.user.displayName} 的备注'),
        content: TextField(
          controller: editor,
          autofocus: true,
          maxLength: 64,
          decoration: const InputDecoration(
            labelText: '好友备注',
            hintText: '留空将清除备注',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, editor.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    editor.dispose();
    if (result == null || !mounted) {
      return;
    }
    await _run(() async {
      if (result.isEmpty) {
        await widget.controller.api.removeFriendRemark(friend.user.id);
      } else {
        await widget.controller.api.setFriendRemark(friend.user.id, result);
      }
    });
  }

  Future<void> _openFriend(FriendEntry friend) async {
    if (_acting) {
      return;
    }
    setState(() => _acting = true);
    try {
      final ConversationView conversation = await widget.controller.api
          .createDirectConversation(friend.user.id);
      if (mounted) {
        widget.onOpenConversation(conversation);
      }
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _friends.isEmpty && _inbox.isEmpty) {
      return const LoadingView(label: '正在加载好友');
    }
    if (_error != null && _friends.isEmpty && _inbox.isEmpty && _outbox.isEmpty) {
      return ErrorView(message: _error!, onRetry: _load);
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _query,
                  enabled: !_acting,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (String value) => unawaited(_search()),
                  decoration: InputDecoration(
                    labelText: '搜索用户名或显示名称',
                    prefixIcon: const Icon(Icons.person_search_outlined),
                    suffixIcon: IconButton(
                      onPressed: _acting ? null : _search,
                      icon: const Icon(Icons.search),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: AppConfig.supportsQrScanner ? '扫描好友二维码' : '粘贴邀请链接',
                onPressed: _acting ? null : _scanInvite,
                icon: Icon(
                  AppConfig.supportsQrScanner
                      ? Icons.qr_code_scanner
                      : Icons.link,
                ),
              ),
            ],
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (_results.isNotEmpty) ...<Widget>[
            _heading(context, '搜索结果'),
            ..._results.map(
              (PublicUser user) => Card(
                child: ListTile(
                  leading: _avatar(user),
                  title: Text(user.displayName),
                  subtitle: Text('@${user.username}'),
                  trailing: FilledButton.tonal(
                    onPressed: _acting
                        ? null
                        : () => _run(() async {
                              await widget.controller.api
                                  .sendFriendRequest(user.id);
                            }),
                    child: const Text('添加'),
                  ),
                ),
              ),
            ),
          ],
          _heading(context, '收到的申请 (${_inbox.length})'),
          if (_inbox.isEmpty)
            const ListTile(title: Text('暂无待处理申请'))
          else
            ..._inbox.map(
              (FriendRequest request) => Card(
                child: ListTile(
                  leading: _avatar(request.requester),
                  title: Text(request.requester.displayName),
                  subtitle: Text('@${request.requester.username}'),
                  trailing: Wrap(
                    spacing: 4,
                    children: <Widget>[
                      IconButton(
                        tooltip: '拒绝',
                        onPressed: _acting
                            ? null
                            : () => _run(() async {
                                  await widget.controller.api
                                      .rejectFriendRequest(request.id);
                                }),
                        icon: const Icon(Icons.close),
                      ),
                      IconButton.filled(
                        tooltip: '接受',
                        onPressed: _acting
                            ? null
                            : () => _run(() async {
                                  await widget.controller.api
                                      .acceptFriendRequest(request.id);
                                }),
                        icon: const Icon(Icons.check),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          _heading(context, '已发送申请 (${_outbox.length})'),
          if (_outbox.isEmpty)
            const ListTile(title: Text('暂无等待对方处理的申请'))
          else
            ..._outbox.map(
              (FriendRequest request) => ListTile(
                leading: _avatar(request.addressee),
                title: Text(request.addressee.displayName),
                subtitle: Text('@${request.addressee.username} · 等待接受'),
              ),
            ),
          _heading(context, '好友 (${_friends.length})'),
          if (_friends.isEmpty)
            const ListTile(title: Text('还没有好友'))
          else
            ..._friends.map(
              (FriendEntry friend) => Card(
                child: ListTile(
                  onTap: _acting ? null : () => _openFriend(friend),
                  leading: _avatar(friend.user),
                  title: Text(friend.displayName),
                  subtitle: Text(
                    friend.remark == null
                        ? '@${friend.user.username}'
                        : '${friend.user.displayName} · @${friend.user.username}',
                  ),
                  trailing: PopupMenuButton<String>(
                    tooltip: '好友操作',
                    enabled: !_acting,
                    onSelected: (String action) {
                      if (action == 'remark') {
                        unawaited(_editRemark(friend));
                      } else if (action == 'clear') {
                        unawaited(
                          _run(() async {
                            await widget.controller.api
                                .removeFriendRemark(friend.user.id);
                          }),
                        );
                      }
                    },
                    itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                      const PopupMenuItem<String>(
                        value: 'remark',
                        child: Text('编辑备注'),
                      ),
                      if (friend.remark != null)
                        const PopupMenuItem<String>(
                          value: 'clear',
                          child: Text('清除备注'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  UserAvatar _avatar(PublicUser user) => UserAvatar(
        repository: widget.controller.avatars,
        userId: user.id,
        avatarVersion: user.avatarVersion,
        displayName: user.displayName,
      );

  Widget _heading(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}
