import 'dart:async';

import 'package:flutter/material.dart';

import '../models/conversation_models.dart';
import '../models/realtime_models.dart';
import '../services/call_service.dart';
import '../state/app_controller.dart';
import 'call_screen.dart';
import 'chat_screen.dart';
import 'circles_screen.dart';
import 'conversations_screen.dart';
import 'friends_screen.dart';
import 'profile_screen.dart';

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
  late final List<Widget> _pages;
  bool _pushNavigationScheduled = false;
  bool _openingPushConversation = false;
  String? _ringingCallId;
  BuildContext? _ringingDialogContext;
  bool _ringingCancelled = false;

  static const List<String> _labels = <String>['会话', '好友', '圈子', '我的'];

  @override
  void initState() {
    super.initState();
    _pages = <Widget>[
      ConversationsScreen(
        controller: widget.controller,
        onOpen: _openConversation,
      ),
      FriendsScreen(
        controller: widget.controller,
        onOpenConversation: _openConversation,
      ),
      CirclesScreen(controller: widget.controller),
      ProfileScreen(controller: widget.controller),
    ];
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
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => ChatScreen(
            controller: widget.controller,
            conversation: target!,
          ),
        ),
      );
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

  void _openConversation(ConversationView conversation) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatScreen(
          controller: widget.controller,
          conversation: conversation,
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

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.controller,
        builder: (BuildContext context, Widget? child) {
          final List<NavigationDestination> destinations = _destinations();
          final Widget content = Column(
            children: <Widget>[
              if (widget.controller.realtimeError != null)
                MaterialBanner(
                  content: Text(
                    '实时连接：${widget.controller.realtimeError}',
                  ),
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
              Expanded(
                child: IndexedStack(
                  index: _selectedIndex,
                  children: _pages,
                ),
              ),
            ],
          );
          return LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= 840;
              return Scaffold(
                appBar: AppBar(title: Text(_labels[_selectedIndex])),
                body: wide
                    ? Row(
                        children: <Widget>[
                          NavigationRail(
                            selectedIndex: _selectedIndex,
                            onDestinationSelected: _select,
                            labelType: NavigationRailLabelType.all,
                            destinations: destinations
                                .map(
                                  (NavigationDestination destination) =>
                                      NavigationRailDestination(
                                    icon: destination.icon,
                                    selectedIcon: destination.selectedIcon,
                                    label: Text(destination.label),
                                  ),
                                )
                                .toList(growable: false),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(child: content),
                        ],
                      )
                    : content,
                bottomNavigationBar: wide
                    ? null
                    : NavigationBar(
                        selectedIndex: _selectedIndex,
                        onDestinationSelected: _select,
                        destinations: destinations,
                      ),
              );
            },
          );
        },
      );

  List<NavigationDestination> _destinations() => <NavigationDestination>[
        NavigationDestination(
          icon: _chatNavigationIcon(Icons.chat_bubble_outline),
          selectedIcon: _chatNavigationIcon(Icons.chat_bubble),
          label: '会话',
        ),
        const NavigationDestination(
          icon: Icon(Icons.people_outline),
          selectedIcon: Icon(Icons.people),
          label: '好友',
        ),
        const NavigationDestination(
          icon: Icon(Icons.groups_outlined),
          selectedIcon: Icon(Icons.groups),
          label: '圈子',
        ),
        const NavigationDestination(
          icon: Icon(Icons.person_outline),
          selectedIcon: Icon(Icons.person),
          label: '我的',
        ),
      ];

  Widget _chatNavigationIcon(IconData icon) => Badge.count(
        count: widget.controller.totalUnreadCount,
        isLabelVisible: widget.controller.totalUnreadCount > 0,
        child: Icon(icon),
      );

  void _select(int index) => setState(() => _selectedIndex = index);
}
