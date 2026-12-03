import 'dart:async';

import 'package:flutter/material.dart';

import '../models/auth_models.dart';
import '../models/conversation_models.dart';
import '../models/realtime_models.dart';
import '../services/call_service.dart';
import '../state/app_controller.dart';
import '../widgets/cipher_widgets.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';
import 'ai_chat_screen.dart';
import 'call_screen.dart';
import 'chat_screen.dart';
import 'circles_screen.dart';
import 'conversations_screen.dart';
import 'friends_screen.dart';
import 'music_screen.dart';
import 'profile_screen.dart';
import 'short_videos_screen.dart';

final class HomeScreen extends StatefulWidget {
  const HomeScreen({required this.controller, super.key});

  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

final class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  StreamSubscription<RealtimeEvent>? _subscription;
  final Set<String> _seenCalls = <String>{};
  final Map<String, List<CallSignal>> _pendingSignals =
      <String, List<CallSignal>>{};
  bool _pushNavigationScheduled = false;
  bool _openingPushConversation = false;
  String? _ringingCallId;
  BuildContext? _ringingDialogContext;
  bool _ringingCancelled = false;

  /// Two-pane layout (window at least [_wideBreakpoint] wide).
  bool _wide = false;

  /// Right-hand pane of the two-pane layout.
  ConversationView? _activeConversation;
  bool _aiOpen = false;

  static const double _wideBreakpoint = 840;
  static const int _chatsTab = 0;
  static const int _friendsTab = 1;
  static const int _musicTab = 3;
  static const int _videosTab = 4;
  static const int _meTab = 5;

  @override
  void initState() {
    super.initState();
    _subscription = widget.controller.realtime.events.listen(_handleRealtime);
    widget.controller.addListener(_handleControllerChange);
    _schedulePushNavigation();
  }

  void _handleControllerChange() {
    _schedulePushNavigation();
  }

  void _schedulePushNavigation() {
    if (_pushNavigationScheduled || !mounted) {
      return;
    }
    _pushNavigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration timeStamp) {
      _pushNavigationScheduled = false;
      if (mounted) {
        unawaited(_openPendingPushConversation());
      }
    });
  }

  Future<void> _openPendingPushConversation() async {
    if (_openingPushConversation) {
      return;
    }
    final String? conversationId =
        widget.controller.consumePendingPushConversationId();
    if (conversationId == null) {
      return;
    }
    _openingPushConversation = true;
    try {
      final List<ConversationView> conversations =
          await widget.controller.api.getConversations();
      if (!mounted) {
        return;
      }
      ConversationView? target;
      for (final ConversationView conversation in conversations) {
        if (conversation.id == conversationId) {
          target = conversation;
          break;
        }
      }
      if (target == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('通知对应的会话当前不可访问')),
        );
        return;
      }
      await _openConversation(target);
    } on Object catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开通知会话：$exception')),
        );
      }
    } finally {
      _openingPushConversation = false;
      if (mounted) {
        _schedulePushNavigation();
      }
    }
  }

  void _handleRealtime(RealtimeEvent event) {
    if (event is! CallSignal) {
      return;
    }
    if (event.eventName == 'call:end' && event.callId == _ringingCallId) {
      // The caller cancelled (or another of our devices answered elsewhere)
      // while the incoming-call dialog is still open.
      _ringingCancelled = true;
      final BuildContext? dialogContext = _ringingDialogContext;
      if (dialogContext != null && dialogContext.mounted) {
        Navigator.of(dialogContext).pop(false);
      }
      return;
    }
    if ((event.eventName == 'call:ice' || event.eventName == 'call:end') &&
        _pendingSignals.containsKey(event.callId)) {
      // Buffered until CallScreen takes over after the user accepts.
      _pendingSignals[event.callId]!.add(event);
      return;
    }
    if (event.eventName != 'call:offer' ||
        event.sdp == null ||
        event.mediaType == null ||
        !_seenCalls.add(event.callId)) {
      return;
    }
    if (_ringingCallId != null || CallService.hasActiveCall) {
      _sendEnd(event, CallEndReason.busy);
      return;
    }
    _pendingSignals[event.callId] = <CallSignal>[];
    unawaited(_showIncomingCall(event));
  }

  void _sendEnd(CallSignal offer, String reason) {
    try {
      widget.controller.realtime.sendCallEnd(
        callId: offer.callId,
        conversationId: offer.conversationId,
        targetUserId: offer.senderUserId,
        reason: reason,
      );
    } on Object {
      // The caller's ring timeout ends the call if this signal is lost.
    }
  }

  Future<void> _showIncomingCall(CallSignal offer) async {
    if (!mounted) {
      return;
    }
    _ringingCallId = offer.callId;
    _ringingCancelled = false;
    final bool accepted = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (BuildContext dialogContext) {
            _ringingDialogContext = dialogContext;
            return AlertDialog(
            icon: Icon(
              offer.mediaType == CallMediaType.video
                  ? Icons.video_call
                  : Icons.call,
            ),
            title: Text(
              offer.mediaType == CallMediaType.video ? '收到视频来电' : '收到音频来电',
            ),
            content: const Text('是否接受此一对一通话？'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('接受'),
              ),
            ],
          );
          },
        ) ??
        false;
    final bool cancelledByCaller = _ringingCancelled;
    _ringingCallId = null;
    _ringingDialogContext = null;
    _ringingCancelled = false;
    final List<CallSignal> buffered =
        _pendingSignals.remove(offer.callId) ?? <CallSignal>[];
    if (!mounted) {
      return;
    }
    if (cancelledByCaller) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('对方已取消通话')),
      );
      return;
    }
    if (!accepted) {
      _sendEnd(offer, CallEndReason.declined);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CallScreen(
          realtime: widget.controller.realtime,
          callId: offer.callId,
          conversationId: offer.conversationId,
          targetUserId: offer.senderUserId,
          displayName: '来电用户',
          mediaType: offer.mediaType!,
          incoming: true,
          initialOffer: offer,
          initialSignals: buffered,
        ),
      ),
    );
  }

  /// Wide windows show the chat next to the list; narrow ones push a page.
  Future<void> _openConversation(ConversationView conversation) async {
    if (_wide) {
      setState(() {
        _selectedIndex = _chatsTab;
        _activeConversation = conversation;
        _aiOpen = false;
      });
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatScreen(
          controller: widget.controller,
          conversation: conversation,
        ),
      ),
    );
  }

  void _openAi() {
    if (_wide) {
      setState(() {
        _selectedIndex = _chatsTab;
        _activeConversation = null;
        _aiOpen = true;
      });
      return;
    }
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) =>
              AiChatScreen(controller: widget.controller),
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChange);
    unawaited(_subscription?.cancel());
    super.dispose();
  }


  // GlobalKeys keep each tab's state when the window crosses the two-pane
  // breakpoint and the pages move to a different parent.
  final GlobalKey _chatsKey = GlobalKey(debugLabel: 'chats');
  final GlobalKey _friendsKey = GlobalKey(debugLabel: 'friends');
  final GlobalKey _circlesKey = GlobalKey(debugLabel: 'circles');
  final GlobalKey _musicKey = GlobalKey(debugLabel: 'music');
  final GlobalKey _videosKey = GlobalKey(debugLabel: 'short-videos');
  final GlobalKey _meKey = GlobalKey(debugLabel: 'me');

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.controller,
        builder: (BuildContext context, Widget? child) => LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            _wide = constraints.maxWidth >= _wideBreakpoint;
            return _wide ? _wideLayout(context) : _narrowLayout(context);
          },
        ),
      );

  Widget _narrowLayout(BuildContext context) => Scaffold(
        body: _withBanners(_pages(context)),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (_selectedIndex != _musicTab && _selectedIndex != _videosTab)
              MiniPlayerBar(
                music: widget.controller.music,
                onOpen: () => _select(_musicTab),
              ),
            NavigationBar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: _select,
              destinations: _destinations(),
            ),
          ],
        ),
      );

  Widget _wideLayout(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final SessionData? session = widget.controller.session;
    return Scaffold(
      body: Row(
        children: <Widget>[
          NavigationRail(
            backgroundColor: colors.surfaceContainer,
            selectedIndex: _selectedIndex,
            onDestinationSelected: _select,
            labelType: NavigationRailLabelType.all,
            indicatorColor: colors.primary.withValues(alpha: 0.16),
            leading: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 12),
              child: session == null
                  ? const SizedBox(height: 40)
                  : Tooltip(
                      message: session.user.displayName,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _select(_meTab),
                        child: UserAvatar(
                          repository: widget.controller.avatars,
                          userId: session.user.id,
                          avatarVersion: session.user.avatarVersion,
                          displayName: session.user.displayName,
                          radius: 20,
                        ),
                      ),
                    ),
            ),
            destinations: _destinations()
                .map(
                  (NavigationDestination destination) => NavigationRailDestination(
                    icon: destination.icon,
                    selectedIcon: destination.selectedIcon,
                    label: Text(destination.label),
                  ),
                )
                .toList(growable: false),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: <Widget>[
                Expanded(child: _withBanners(_pages(context))),
                if (_selectedIndex != _musicTab && _selectedIndex != _videosTab)
                  MiniPlayerBar(
                    music: widget.controller.music,
                    onOpen: () => _select(_musicTab),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _withBanners(Widget body) => Column(
        children: <Widget>[
          if (widget.controller.realtimeError != null)
            MaterialBanner(
              content: Text('实时连接：${widget.controller.realtimeError}'),
              leading: const Icon(Icons.cloud_off_outlined),
              actions: <Widget>[
                TextButton(
                  onPressed: widget.controller.clearRealtimeError,
                  child: const Text('关闭'),
                ),
              ],
            ),
          if (widget.controller.foregroundPushNotice != null)
            MaterialBanner(
              content: Text(widget.controller.foregroundPushNotice!),
              leading: const Icon(Icons.notifications_active_outlined),
              actions: <Widget>[
                TextButton(
                  onPressed: widget.controller.clearForegroundPushNotice,
                  child: const Text('知道了'),
                ),
              ],
            ),
          if (widget.controller.backupNotice != null)
            MaterialBanner(
              content: Text(widget.controller.backupNotice!),
              leading: const Icon(Icons.settings_backup_restore),
              actions: <Widget>[
                TextButton(
                  onPressed: widget.controller.clearBackupNotice,
                  child: const Text('知道了'),
                ),
              ],
            ),
          Expanded(child: body),
        ],
      );

  Widget _pages(BuildContext context) => IndexedStack(
        index: _selectedIndex,
        children: <Widget>[
          _chatsPage(context),
          _titled(
            title: '通讯录',
            child: FriendsScreen(
              key: _friendsKey,
              controller: widget.controller,
              onOpenConversation: _openConversation,
            ),
          ),
          _titled(
            title: '圈子',
            child: CirclesScreen(key: _circlesKey, controller: widget.controller),
          ),
          MusicScreen(key: _musicKey, music: widget.controller.music),
          ShortVideosScreen(
            key: _videosKey,
            controller: widget.controller,
            active: _selectedIndex == _videosTab,
          ),
          _titled(
            title: '我',
            child: ProfileScreen(key: _meKey, controller: widget.controller),
          ),
        ],
      );

  Widget _titled({required String title, required Widget child}) =>
      Column(
        children: <Widget>[
          PageHeader(title: title),
          Expanded(child: child),
        ],
      );

  Widget _chatsPage(BuildContext context) {
    final Widget list = ConversationsScreen(
      key: _chatsKey,
      controller: widget.controller,
      onOpen: _openConversation,
      onOpenAi: _openAi,
      selectedId: _wide ? _activeConversation?.id : null,
      aiSelected: _wide && _aiOpen,
      actions: <Widget>[
        IconButton(
          tooltip: 'AI 助手',
          onPressed: _openAi,
          icon: const Icon(Icons.auto_awesome_outlined),
        ),
        IconButton(
          tooltip: '解码工具',
          onPressed: () => showDecodeTool(context),
          icon: const Icon(Icons.key_outlined),
        ),
        IconButton(
          tooltip: '添加好友',
          onPressed: () => _select(_friendsTab),
          icon: const Icon(Icons.person_add_alt_1_outlined),
        ),
      ],
    );
    if (!_wide) {
      return list;
    }
    final ConversationView? active = _activeConversation;
    final Widget detail = _aiOpen
        ? AiChatScreen(
            key: const ValueKey<String>('ai-chat'),
            controller: widget.controller,
            embedded: true,
          )
        : active != null
            ? ChatScreen(
                key: ValueKey<String>('chat-${active.id}'),
                controller: widget.controller,
                conversation: active,
                embedded: true,
              )
            : const _EmptyDetail();
    return Row(
      children: <Widget>[
        SizedBox(width: 340, child: list),
        const VerticalDivider(width: 1),
        Expanded(child: detail),
      ],
    );
  }

  List<NavigationDestination> _destinations() => <NavigationDestination>[
        NavigationDestination(
          icon: _chatNavigationIcon(Icons.chat_bubble_outline),
          selectedIcon: _chatNavigationIcon(Icons.chat_bubble),
          label: '消息',
        ),
        const NavigationDestination(
          icon: Icon(Icons.contacts_outlined),
          selectedIcon: Icon(Icons.contacts),
          label: '通讯录',
        ),
        const NavigationDestination(
          icon: Icon(Icons.groups_outlined),
          selectedIcon: Icon(Icons.groups),
          label: '圈子',
        ),
        NavigationDestination(
          icon: _musicNavigationIcon(Icons.music_note_outlined),
          selectedIcon: _musicNavigationIcon(Icons.music_note),
          label: '音乐',
        ),
        const NavigationDestination(
          icon: Icon(Icons.ondemand_video_outlined),
          selectedIcon: Icon(Icons.ondemand_video),
          label: '短视频',
        ),
        const NavigationDestination(
          icon: Icon(Icons.person_outline),
          selectedIcon: Icon(Icons.person),
          label: '我',
        ),
      ];

  Widget _chatNavigationIcon(IconData icon) => Badge.count(
        count: widget.controller.totalUnreadCount,
        isLabelVisible: widget.controller.totalUnreadCount > 0,
        child: Icon(icon),
      );

  Widget _musicNavigationIcon(IconData icon) => ListenableBuilder(
        listenable: widget.controller.music,
        builder: (BuildContext context, Widget? child) => Badge(
          smallSize: 7,
          isLabelVisible: widget.controller.music.playing,
          child: Icon(icon),
        ),
      );

  void _select(int index) {
    if (index == _videosTab && widget.controller.music.playing) {
      unawaited(widget.controller.music.togglePlay());
    }
    setState(() => _selectedIndex = index);
  }
}

final class _EmptyDetail extends StatelessWidget {
  const _EmptyDetail();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLowest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.forum_outlined,
              size: 72,
              color: theme.colorScheme.outlineVariant,
            ),
            const SizedBox(height: 14),
            Text(
              'MYChat',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '选择左侧的会话开始聊天',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.lock_outline, size: 14, color: theme.colorScheme.outline),
                const SizedBox(width: 4),
                Text(
                  '消息端到端加密，服务器无法读取',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
