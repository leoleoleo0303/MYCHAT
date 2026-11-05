import 'dart:async';

import 'package:flutter/material.dart';

import '../models/conversation_models.dart';
import '../models/realtime_models.dart';
import '../state/app_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';

typedef OpenConversation = void Function(ConversationView conversation);

final class ConversationsScreen extends StatefulWidget {
  const ConversationsScreen({
    required this.controller,
    required this.onOpen,
    super.key,
  });

  final AppController controller;
  final OpenConversation onOpen;

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

final class _ConversationsScreenState extends State<ConversationsScreen> {
  List<ConversationView> _conversations = const <ConversationView>[];
  StreamSubscription<RealtimeEvent>? _subscription;
  bool _loading = true;
  bool _loadRunning = false;
  bool _reloadRequested = false;
  int _domainRevision = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _domainRevision = widget.controller.domainRevision;
    widget.controller.addListener(_handleControllerChange);
    _subscription = widget.controller.realtime.events.listen(_handleRealtime);
    unawaited(_load());
  }

  void _handleControllerChange() {
    if (_domainRevision == widget.controller.domainRevision) {
      return;
    }
    _domainRevision = widget.controller.domainRevision;
    unawaited(_load(silent: true));
  }

  void _handleRealtime(RealtimeEvent event) {
    if (event is MessageNotification || event is CircleChangedNotification) {
      // Joining, leaving, or dissolving a circle adds or removes a chat.
      unawaited(_load(silent: true));
    } else if (event is UnreadNotification) {
      final int index = _conversations.indexWhere(
        (ConversationView item) => item.id == event.conversationId,
      );
      if (index >= 0 && mounted) {
        final List<ConversationView> updated =
            List<ConversationView>.of(_conversations);
        updated[index] = updated[index].copyWith(
          unreadCount: event.unreadCount,
        );
        setState(() => _conversations = updated);
      }
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (_loadRunning) {
      _reloadRequested = true;
      return;
    }
    _loadRunning = true;
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      do {
        _reloadRequested = false;
        final List<ConversationView> value =
            await widget.controller.api.getConversations();
        if (!mounted) {
          return;
        }
        for (final ConversationView conversation in value) {
          widget.controller.ai.registerConversation(conversation);
        }
        setState(() {
          _conversations = value;
          _loading = false;
          _error = null;
        });
      } while (_reloadRequested && mounted);
    } on Object catch (exception) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = exception.toString();
        });
      }
    } finally {
      _loadRunning = false;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChange);
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const LoadingView(label: '正在加载会话');
    }
    if (_error != null && _conversations.isEmpty) {
      return ErrorView(message: _error!, onRetry: _load);
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: _conversations.isEmpty
          ? const CustomScrollView(
              physics: AlwaysScrollableScrollPhysics(),
              slivers: <Widget>[
                SliverFillRemaining(
                  child: EmptyView(
                    icon: Icons.chat_bubble_outline,
                    message: '暂无会话\n请先在“好友”页添加好友，或在“圈子”页加入圈子',
                  ),
                ),
              ],
            )
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _conversations.length,
              separatorBuilder: (BuildContext context, int index) =>
                  const SizedBox(height: 6),
              itemBuilder: (BuildContext context, int index) {
                final ConversationView conversation = _conversations[index];
                final LastMessageSummary? last = conversation.lastMessage;
                final ConversationCircle? circle = conversation.circle;
                final String prefix = circle != null
                    ? '圈子 · ${circle.memberCount} 人'
                    : '@${conversation.otherUser!.username}';
                return Card(
                  child: ListTile(
                    onTap: () => widget.onOpen(conversation),
                    leading: Badge.count(
                      count: conversation.unreadCount,
                      isLabelVisible: conversation.unreadCount > 0,
                      child: circle != null
                          ? const CircleAvatar(child: Icon(Icons.groups_outlined))
                          : UserAvatar(
                              repository: widget.controller.avatars,
                              userId: conversation.otherUser!.id,
                              avatarVersion: conversation.otherUser!.avatarVersion,
                              displayName: conversation.displayName,
                            ),
                    ),
                    title: Text(conversation.displayName),
                    subtitle: Text(
                      last == null
                          ? '$prefix · 暂无消息'
                          : '${circle != null ? '圈子 · ' : ''}'
                              '${last.kind == 'FILE' ? '图片/视频/文件' : '加密消息'} · '
                              '${compactDateTime(last.createdAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                  ),
                );
              },
            ),
    );
  }
}
