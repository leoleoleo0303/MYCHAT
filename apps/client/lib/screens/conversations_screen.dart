import 'dart:async';

import 'package:flutter/material.dart';

import '../models/conversation_models.dart';
import '../models/realtime_models.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';

typedef OpenConversation = void Function(ConversationView conversation);

final class ConversationsScreen extends StatefulWidget {
  const ConversationsScreen({
    required this.controller,
    required this.onOpen,
    this.onOpenAi,
    this.selectedId,
    this.aiSelected = false,
    this.actions = const <Widget>[],
    super.key,
  });

  final AppController controller;
  final OpenConversation onOpen;

  /// Opens the AI chat. The pinned "AI 助手" row is hidden when null.
  final VoidCallback? onOpenAi;

  /// Highlighted row in the two-pane layout.
  final String? selectedId;
  final bool aiSelected;
  final List<Widget> actions;

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

final class _ConversationsScreenState extends State<ConversationsScreen> {
  final TextEditingController _filter = TextEditingController();
  List<ConversationView> _conversations = const <ConversationView>[];
  StreamSubscription<RealtimeEvent>? _subscription;
  bool _loading = true;
  bool _loadRunning = false;
  bool _reloadRequested = false;
  int _domainRevision = 0;
  String? _error;
  final Set<String> _previewLoading = <String>{};

  @override
  void initState() {
    super.initState();
    _domainRevision = widget.controller.domainRevision;
    widget.controller.addListener(_handleControllerChange);
    _subscription = widget.controller.realtime.events.listen(_handleRealtime);
    _filter.addListener(() => setState(() {}));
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
    if (event is MessageEditedNotification) {
      widget.controller.messages.forgetPreview(event.id);
    }
    if (event is MessageNotification ||
        event is CircleChangedNotification ||
        event is MessageRecalledNotification ||
        event is MessageRemovedNotification ||
        event is MessageEditedNotification ||
        event is ConversationClearedNotification ||
        event is FriendsChangedNotification ||
        event is RealtimeConnected) {
      // Joining, leaving, or dissolving a circle adds or removes a chat;
      // recalls, edits and deletes change the last-message preview.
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
        unawaited(_loadPreviews(value));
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

  /// Decrypts the newest message of each conversation, one at a time, for
  /// the preview line. Results are cached by message id, so a reload only
  /// fetches conversations whose last message changed.
  Future<void> _loadPreviews(List<ConversationView> conversations) async {
    for (final ConversationView conversation in conversations) {
      final LastMessageSummary? last = conversation.lastMessage;
      if (!mounted) {
        return;
      }
      if (last == null ||
          last.recalledAt != null ||
          widget.controller.messages.previewFor(last.id) != null ||
          !_previewLoading.add(last.id)) {
        continue;
      }
      try {
        final String? text = await widget.controller.messages
            .loadPreview(conversation.id, last.id);
        if (text != null && mounted) {
          setState(() {});
        }
      } on Object {
        // The row keeps its generic "加密消息" preview.
      } finally {
        _previewLoading.remove(last.id);
      }
    }
  }

  String _preview(ConversationView conversation) {
    final LastMessageSummary? last = conversation.lastMessage;
    if (last == null) {
      return conversation.circle != null
          ? '圈子 · ${conversation.circle!.memberCount} 人'
          : '还没有消息，打个招呼吧';
    }
    final bool mine = last.senderUserId == widget.controller.session?.user.id;
    if (last.recalledAt != null) {
      return mine ? '你撤回了一条消息' : '对方撤回了一条消息';
    }
    final String text = widget.controller.messages.previewFor(last.id) ??
        (last.kind == 'FILE' ? '[文件]' : '[加密消息]');
    return conversation.circle != null && mine ? '我：$text' : text;
  }

  List<ConversationView> get _visible {
    final String query = _filter.text.trim().toLowerCase();
    if (query.isEmpty) {
      return _conversations;
    }
    return _conversations.where((ConversationView item) {
      final String username = item.otherUser?.username.toLowerCase() ?? '';
      return item.displayName.toLowerCase().contains(query) ||
          username.contains(query) ||
          (item.circle?.name.toLowerCase().contains(query) ?? false);
    }).toList(growable: false);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChange);
    unawaited(_subscription?.cancel());
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final List<ConversationView> visible = _visible;
    return ColoredBox(
      color: colors.surface,
      child: Column(
        children: <Widget>[
          PageHeader(title: '消息', actions: widget.actions),
          Material(
            color: colors.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: SizedBox(
                height: 38,
                child: TextField(
                  controller: _filter,
                  textInputAction: TextInputAction.search,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    hintText: '搜索会话',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    contentPadding: EdgeInsets.zero,
                    fillColor: colors.surface,
                    suffixIcon: _filter.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除',
                            iconSize: 18,
                            onPressed: _filter.clear,
                            icon: const Icon(Icons.close),
                          ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(child: _body(context, visible)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, List<ConversationView> visible) {
    if (_loading) {
      return const LoadingView(label: '正在加载会话');
    }
    if (_error != null && _conversations.isEmpty) {
      return ErrorView(message: _error!, onRetry: _load);
    }
    final bool showAi = widget.onOpenAi != null && _filter.text.trim().isEmpty;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 12),
        itemCount: visible.length + (showAi ? 1 : 0) + (visible.isEmpty ? 1 : 0),
        itemBuilder: (BuildContext context, int index) {
          if (showAi) {
            if (index == 0) {
              return _aiRow(context);
            }
            index -= 1;
          }
          if (visible.isEmpty) {
            return Padding(
              padding: const EdgeInsets.only(top: 48),
              child: EmptyView(
                icon: Icons.chat_bubble_outline,
                message: _filter.text.trim().isEmpty
                    ? '暂无会话\n去“通讯录”添加好友，或在“圈子”加入群聊'
                    : '没有匹配的会话',
              ),
            );
          }
          return _conversationRow(context, visible[index]);
        },
      ),
    );
  }

  Widget _aiRow(BuildContext context) => ListenableBuilder(
        listenable: widget.controller.ai,
        builder: (BuildContext context, Widget? child) {
          final bool configured = widget.controller.ai.settings.chatReady;
          return _ConversationTile(
            selected: widget.aiSelected,
            leading: const InitialAvatar(
              seed: 'ai',
              label: 'AI',
              icon: Icons.auto_awesome,
              color: Color(0xFF7C5CFC),
            ),
            title: 'AI 助手',
            preview: configured ? '已配置 · 点击开始对话' : '填写 API Key 即可与 AI 对话',
            time: null,
            unread: 0,
            pinned: true,
            onTap: widget.onOpenAi!,
          );
        },
      );

  Widget _conversationRow(BuildContext context, ConversationView conversation) {
    final ConversationCircle? circle = conversation.circle;
    return _ConversationTile(
      selected: conversation.id == widget.selectedId,
      leading: circle != null
          ? InitialAvatar(
              seed: conversation.id,
              label: circle.name,
              icon: Icons.groups_rounded,
            )
          : UserAvatar(
              repository: widget.controller.avatars,
              userId: conversation.otherUser!.id,
              avatarVersion: conversation.otherUser!.avatarVersion,
              displayName: conversation.displayName,
            ),
      title: conversation.displayName,
      preview: _preview(conversation),
      time: conversation.lastMessage?.createdAt ?? conversation.updatedAt,
      unread: conversation.unreadCount,
      onTap: () => widget.onOpen(conversation),
    );
  }
}

final class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.selected,
    required this.leading,
    required this.title,
    required this.preview,
    required this.time,
    required this.unread,
    required this.onTap,
    this.pinned = false,
  });

  final bool selected;
  final Widget leading;
  final String title;
  final String preview;
  final DateTime? time;
  final int unread;
  final bool pinned;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ChatColors chat = ChatColors.resolve(context);
    final Color background = selected
        ? colors.primary.withValues(alpha: 0.12)
        : pinned
            ? colors.surfaceContainerLowest
            : Colors.transparent;
    return Material(
      color: background,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: <Widget>[
              Badge(
                isLabelVisible: unread > 0,
                label: Text(unread > 99 ? '99+' : '$unread'),
                offset: const Offset(4, -4),
                child: SizedBox(width: 46, height: 46, child: FittedBox(child: leading)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (time != null)
                          Text(
                            listTime(time!),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: chat.meta,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: unread > 0 ? colors.onSurface : chat.meta,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
