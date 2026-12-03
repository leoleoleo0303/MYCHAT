import 'dart:async';

import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../models/ai_models.dart';
import '../models/circle_models.dart';
import '../models/conversation_models.dart';
import '../models/message_models.dart';
import '../models/realtime_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/api_client.dart';
import '../services/cipher_codec.dart';
import '../services/location_service.dart';
import '../state/app_controller.dart';
import '../state/app_route_observer.dart';
import '../theme/app_theme.dart';
import '../widgets/cipher_widgets.dart';
import '../widgets/common_widgets.dart';
import '../widgets/emoji_panel.dart';
import '../widgets/location_widgets.dart';
import '../widgets/media_widgets.dart';
import '../widgets/user_avatar.dart';
import 'ai_settings_screen.dart';
import 'call_screen.dart';
import 'circle_detail_screen.dart';

final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.controller,
    required this.conversation,
    this.embedded = false,
    super.key,
  });

  final AppController controller;
  final ConversationView conversation;

  /// Shown in the right pane of the wide layout (no back button).
  final bool embedded;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

enum _Attachment { image, video, file, location, cipher, aiImage, mediaLibrary }

/// A send that failed and can be retried from the chat.
final class _FailedSend {
  _FailedSend({required this.preview, required this.icon, required this.send})
      : id = DateTime.now().microsecondsSinceEpoch.toString();

  final String id;
  final String preview;
  final IconData icon;
  final Future<void> Function() send;
  String? error;
}

/// The message the composer is currently replying to.
final class _ReplyDraft {
  const _ReplyDraft({required this.reference, required this.senderName});

  final ReplyReference reference;
  final String senderName;
}

final class _ChatScreenState extends State<ChatScreen>
    with WidgetsBindingObserver, RouteAware {
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final Map<String, DecryptedMessage> _decrypted =
      <String, DecryptedMessage>{};
  List<MessageView> _messages = const <MessageView>[];
  StreamSubscription<RealtimeEvent>? _subscription;
  Map<String, String> _memberNames = const <String, String>{};
  String? _nextCursor;
  String? _error;
  bool _loading = true;
  bool _sending = false;
  bool _syncing = false;
  bool _syncRequested = false;
  bool _loadingOlder = false;
  bool _readRunning = false;
  bool _readRequested = false;
  bool _routeSubscribed = false;
  bool _appResumed = true;
  _ReplyDraft? _replyTo;
  final LocationService _location = const LocationService();
  final FocusNode _composerFocus = FocusNode();
  bool _emojiOpen = false;
  bool _composerHasText = false;

  /// Sends that failed; kept so the user can resend or discard them.
  final List<_FailedSend> _failed = <_FailedSend>[];

  /// Cipher messages decoded on this device (memory only, never persisted).
  final Map<String, String> _decodedCipher = <String, String>{};

  /// Last password that unlocked something, tried first for other messages.
  String? _lastCipherPassword;

  AiAssistantService get _ai => widget.controller.ai;
  ConversationView get _conversation => widget.conversation;
  bool get _isGroup => _conversation.isGroup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appResumed =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _subscription = widget.controller.realtime.events.listen(_handleRealtime);
    _composer.addListener(_handleComposerChange);
    _ai.registerConversation(_conversation);
    _ai.addListener(_handleAiChange);
    unawaited(_prepareAi());
    unawaited(_loadMembers());
    unawaited(_loadInitial());
  }

  Future<void> _prepareAi() async {
    try {
      await _ai.ensureLoaded();
      await _ai.loadConversation(_conversation.id);
      await _ai.loadIntents(_conversation.id);
    } on Object {
      // The chat works without the assistant.
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _handleAiChange() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadMembers() async {
    final ConversationCircle? circle = _conversation.circle;
    if (circle == null) {
      return;
    }
    try {
      final List<CircleMember> members =
          await widget.controller.api.getCircleMembers(circle.id);
      if (mounted) {
        setState(() {
          _memberNames = <String, String>{
            for (final CircleMember member in members)
              member.user.id: member.user.displayName,
          };
        });
      }
    } on Object {
      // Sender names fall back to a generic label.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_routeSubscribed) {
      final ModalRoute<dynamic>? route = ModalRoute.of(context);
      if (route is PageRoute<dynamic>) {
        appRouteObserver.subscribe(this, route);
        _routeSubscribed = true;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (_appResumed) {
      unawaited(_markVisibleRead());
    }
  }

  @override
  void didPopNext() {
    unawaited(_markVisibleRead());
  }

  void _handleRealtime(RealtimeEvent event) {
    if (event is MessageNotification &&
        event.conversationId == _conversation.id) {
      unawaited(_syncLatest());
    } else if (event is ReceiptNotification &&
        event.conversationId == _conversation.id) {
      if (_isGroup) {
        // Group receipts are aggregated server-side; refetch the counts.
        unawaited(_syncLatest());
      } else {
        _applyReceiptUpdates(event.receipts);
      }
    } else if (event is MessageRecalledNotification &&
        event.conversationId == _conversation.id) {
      _applyRecall(event.id, event.recalledAt);
    } else if (event is MessageRemovedNotification &&
        event.conversationId == _conversation.id) {
      _removeLocally(event.id);
    } else if (event is MessageEditedNotification &&
        event.conversationId == _conversation.id) {
      // Forget the old plaintext so the merge re-decrypts the new ciphertext.
      _decrypted.remove(event.id);
      _decodedCipher.remove(event.id);
      unawaited(_syncLatest());
    } else if (event is ConversationClearedNotification &&
        event.conversationId == _conversation.id) {
      setState(() {
        _messages = const <MessageView>[];
        _decrypted.clear();
        _decodedCipher.clear();
        _nextCursor = null;
      });
    } else if (event is RealtimeConnected) {
      // Catch up on anything sent or recalled while the socket was down.
      unawaited(_syncLatest());
    } else if (event is CircleChangedNotification &&
        event.circleId == _conversation.circle?.id) {
      unawaited(_loadMembers());
    }
  }

  void _applyRecall(String messageId, DateTime recalledAt) {
    if (!mounted) {
      return;
    }
    setState(() {
      _messages = _messages
          .map(
            (MessageView message) => message.id == messageId && !message.recalled
                ? message.copyAsRecalled(recalledAt)
                : message,
          )
          .toList(growable: false);
      _decrypted[messageId] = const DecryptedMessage.unavailable();
      if (_replyTo?.reference.messageId == messageId) {
        _replyTo = null;
      }
    });
  }

  void _removeLocally(String messageId) {
    if (!mounted) {
      return;
    }
    setState(() {
      _messages = _messages
          .where((MessageView message) => message.id != messageId)
          .toList(growable: false);
      _decrypted.remove(messageId);
      _decodedCipher.remove(messageId);
      if (_replyTo?.reference.messageId == messageId) {
        _replyTo = null;
      }
    });
  }

  Future<void> _deleteMessage(MessageView message, {required bool forEveryone}) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(forEveryone ? '删除双方的这条消息？' : '删除这条消息？'),
        content: Text(
          forEveryone
              ? '你和对方的所有设备上都会删除，服务器上的密文也会一起删除，无法恢复。'
              : '只从你的设备上删除（你的其他设备同步删除），对方仍能看到。',
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      await widget.controller.messages.delete(message.id, forEveryone: forEveryone);
      _removeLocally(message.id);
      widget.controller.notifyDomainChanged();
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '删除失败：$error');
      }
    }
  }

  Future<void> _editMessage(MessageView message, DecryptedMessage decrypted) async {
    final TextEditingController controller = TextEditingController(text: decrypted.text);
    final String? next = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('编辑消息'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: 2,
            maxLines: 8,
          ),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null || next.trim().isEmpty || next == decrypted.text || !mounted) {
      return;
    }
    try {
      final MessageView updated = await widget.controller.messages.editText(
        message: message,
        original: decrypted,
        newText: next,
      );
      final DecryptedMessage plain = await widget.controller.messages.decrypt(updated);
      if (!mounted) {
        return;
      }
      setState(() {
        _messages = _messages
            .map((MessageView m) => m.id == updated.id ? updated : m)
            .toList(growable: false);
        _decrypted[updated.id] = plain;
      });
    } on ApiException catch (error) {
      if (mounted) {
        setState(() => _error = error.statusCode == 409 ? '只能编辑 24 小时内发送的文字消息' : '编辑失败：$error');
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '编辑失败：$error');
      }
    }
  }

  Future<void> _clearHistory() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('清空聊天记录？'),
        content: const Text('只清空你自己所有设备上的记录，对方不受影响。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清空')),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      await widget.controller.messages.clearConversation(_conversation.id);
      if (mounted) {
        setState(() {
          _messages = const <MessageView>[];
          _decrypted.clear();
          _decodedCipher.clear();
          _failed.clear();
          _nextCursor = null;
        });
        widget.controller.notifyDomainChanged();
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '清空失败：$error');
      }
    }
  }

  String _senderName(String userId) {
    if (userId == widget.controller.session?.user.id) {
      return '我';
    }
    if (_isGroup) {
      return _memberNames[userId] ?? '成员';
    }
    return _conversation.displayName;
  }

  Future<void> _loadInitial() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MessagePage page = await widget.controller.messages.getMessages(
        conversationId: _conversation.id,
      );
      final List<MessageView> chronological =
          page.items.reversed.toList(growable: false);
      final Map<String, DecryptedMessage> decrypted =
          await _decryptAll(chronological);
      if (!mounted) {
        return;
      }
      setState(() {
        _messages = chronological;
        _decrypted
          ..clear()
          ..addAll(decrypted);
        _nextCursor = page.nextCursor;
        _loading = false;
      });
      _scrollToEnd();
      unawaited(_markVisibleRead());
    } on Object catch (exception) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = exception.toString();
        });
      }
    }
  }

  Future<void> _loadOlder() async {
    final String? cursor = _nextCursor;
    if (cursor == null || _loadingOlder) {
      return;
    }
    setState(() => _loadingOlder = true);
    try {
      final MessagePage page = await widget.controller.messages.getMessages(
        conversationId: _conversation.id,
        cursor: cursor,
      );
      final List<MessageView> older =
          page.items.reversed.toList(growable: false);
      final Map<String, DecryptedMessage> decrypted = await _decryptAll(older);
      if (!mounted) {
        return;
      }
      final Set<String> known =
          _messages.map((MessageView message) => message.id).toSet();
      setState(() {
        _messages = <MessageView>[
          ...older.where((MessageView message) => !known.contains(message.id)),
          ..._messages,
        ];
        _decrypted.addAll(decrypted);
        _nextCursor = page.nextCursor;
      });
      unawaited(_markVisibleRead());
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _loadingOlder = false);
      }
    }
  }

  Future<void> _syncLatest() async {
    if (_syncing) {
      _syncRequested = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncRequested = false;
        final MessagePage page = await widget.controller.messages.getMessages(
          conversationId: _conversation.id,
        );
        final Map<String, MessageView> merged = <String, MessageView>{
          for (final MessageView message in _messages) message.id: message,
          for (final MessageView message in page.items) message.id: message,
        };
        final List<MessageView> chronological = merged.values.toList()
          ..sort((MessageView left, MessageView right) {
            final int byTime = left.createdAt.compareTo(right.createdAt);
            return byTime != 0 ? byTime : left.id.compareTo(right.id);
          });
        final List<MessageView> unknown = chronological
            .where((MessageView message) => !_decrypted.containsKey(message.id))
            .toList(growable: false);
        final Map<String, DecryptedMessage> decrypted =
            await _decryptAll(unknown);
        if (!mounted) {
          return;
        }
        setState(() {
          _messages = chronological;
          _decrypted.addAll(decrypted);
          _error = null;
        });
      } while (_syncRequested && mounted);
      _scrollToEnd();
      unawaited(_markVisibleRead());
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      _syncing = false;
      if (_syncRequested && mounted) {
        _syncRequested = false;
        unawaited(_syncLatest());
      }
    }
  }

  void _applyReceiptUpdates(List<MessageReceiptUpdate> updates) {
    if (!mounted || updates.isEmpty) {
      return;
    }
    final Map<String, MessageReceiptView> byId = <String, MessageReceiptView>{
      for (final MessageReceiptUpdate update in updates)
        update.messageId: update.receipt,
    };
    bool changed = false;
    final List<MessageView> next = _messages.map((MessageView message) {
      final MessageReceiptView? receipt = byId[message.id];
      if (receipt == null) {
        return message;
      }
      changed = true;
      return message.copyWithReceipt(receipt);
    }).toList(growable: false);
    if (changed) {
      setState(() => _messages = next);
    }
  }

  Future<void> _markVisibleRead() async {
    if (!_canMarkRead()) {
      return;
    }
    if (_readRunning) {
      _readRequested = true;
      return;
    }
    _readRunning = true;
    try {
      do {
        _readRequested = false;
        final String? currentUserId = widget.controller.session?.user.id;
        if (currentUserId == null || !_canMarkRead()) {
          return;
        }
        final List<String> ids = _messages
            .where(
              (MessageView message) =>
                  message.senderUserId != currentUserId &&
                  message.receipt.status != MessageReceiptStatus.read,
            )
            .map((MessageView message) => message.id)
            .take(100)
            .toList(growable: false);
        if (ids.isEmpty) {
          return;
        }
        final MessageReceiptUpdateResult result =
            await widget.controller.messages.markRead(
          conversationId: _conversation.id,
          messageIds: ids,
        );
        if (!mounted) {
          return;
        }
        _applyReceiptUpdates(result.receipts);
      } while (_readRequested && mounted && _canMarkRead());
    } on Object {
      if (mounted) {
        setState(() => _error = '消息已显示，但已读状态暂时未同步');
      }
    } finally {
      _readRunning = false;
      if (_readRequested && mounted && _canMarkRead()) {
        _readRequested = false;
        unawaited(_markVisibleRead());
      }
    }
  }

  bool _canMarkRead() =>
      mounted &&
      _appResumed &&
      (ModalRoute.of(context)?.isCurrent ?? false) &&
      !_loading;

  Future<Map<String, DecryptedMessage>> _decryptAll(
    List<MessageView> messages,
  ) async {
    final Map<String, DecryptedMessage> values = <String, DecryptedMessage>{};
    for (final MessageView message in messages) {
      values[message.id] = await widget.controller.messages.decrypt(message);
    }
    return values;
  }

  /// Runs a send action with the shared busy indicator. When [failedPreview]
  /// is given, a failure is kept in the chat as a resendable item instead of
  /// only showing an error banner.
  Future<bool> _withSending(
    Future<void> Function() action, {
    String? failedPreview,
    IconData failedIcon = Icons.chat_bubble_outline,
    _FailedSend? retrying,
  }) async {
    if (_sending) {
      return false;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await action();
      if (retrying != null) {
        _failed.remove(retrying);
      }
      await _syncLatest();
      return true;
    } on Object catch (exception) {
      if (mounted) {
        setState(() {
          if (retrying != null) {
            retrying.error = exception.toString();
          } else if (failedPreview != null) {
            _failed.add(
              _FailedSend(preview: failedPreview, icon: failedIcon, send: action)
                ..error = exception.toString(),
            );
            _scrollToEnd();
          } else {
            _error = exception.toString();
          }
        });
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _retry(_FailedSend item) =>
      _withSending(item.send, retrying: item);

  Future<void> _sendText() async {
    final String text = _composer.text;
    // The composer stays editable during a send (so it keeps focus); Enter
    // is ignored until the previous message finishes instead of dropping text.
    if (text.trim().isEmpty || _sending) {
      return;
    }
    if (text.trimLeft().startsWith('/')) {
      // Only clear what was submitted, not text typed while it was sending.
      if (await _runCommand(text.trim()) && _composer.text == text) {
        _composer.clear();
      }
      return;
    }
    final ReplyReference? reply = _replyTo?.reference;
    // The text moves into the chat (sent or resendable) either way.
    _composer.clear();
    setState(() => _replyTo = null);
    await _withSending(
      () async {
        await widget.controller.messages.sendText(
          conversationId: _conversation.id,
          text: text,
          reply: reply,
        );
        _ai.noteManualSend(_conversation.id);
      },
      failedPreview: text,
    );
  }

  // ------------------------------------------------------------ commands

  /// Handles `/command`. Returns true when the input was consumed.
  Future<bool> _runCommand(String input) async {
    final int space = input.indexOf(RegExp(r'\s'));
    final String name = (space < 0 ? input : input.substring(0, space)).toLowerCase();
    final String rest = space < 0 ? '' : input.substring(space).trim();
    final CipherScheme? scheme = switch (name) {
      '/b64' || '/base64' => CipherScheme.base64,
      '/hex' => CipherScheme.hex,
      '/rot13' => CipherScheme.rot13,
      '/morse' => CipherScheme.morse,
      '/rev' || '/reverse' => CipherScheme.reverse,
      _ => null,
    };
    if (scheme != null) {
      if (rest.isEmpty) {
        _showCommandHelp();
        return false;
      }
      await _sendCipher(scheme: scheme, text: rest);
      return true;
    }
    switch (name) {
      case '/lock':
        final int split = rest.indexOf(RegExp(r'\s'));
        if (split <= 0) {
          _showCommandHelp();
          return false;
        }
        await _sendCipher(
          scheme: CipherScheme.password,
          text: rest.substring(split).trim(),
          password: rest.substring(0, split),
        );
        return true;
      case '/decode':
        await _decodeAll();
        return true;
      case '/unlock':
        if (rest.isEmpty) {
          _showCommandHelp();
          return false;
        }
        await _decodeAll(password: rest);
        return true;
      case '/dec':
        await showDecodeTool(context, initial: rest);
        return true;
      case '/help':
      default:
        _showCommandHelp();
        return name == '/help';
    }
  }

  void _showCommandHelp() {
    showDialog<void>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('指令'),
        content: SelectableText(
          cipherCommandHelp,
          style: const TextStyle(fontFamily: 'monospace', height: 1.5),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
        ],
      ),
    );
  }

  Future<void> _composeCipher() async {
    final CipherDraft? draft = await composeCipherMessage(
      context,
      initialText: _composer.text,
    );
    if (draft == null || !mounted) {
      return;
    }
    _composer.clear();
    await _sendCipher(
      scheme: draft.scheme,
      text: draft.text,
      password: draft.password,
      hint: draft.hint,
    );
  }

  Future<void> _sendCipher({
    required CipherScheme scheme,
    required String text,
    String? password,
    String? hint,
  }) =>
      _withSending(
        () => widget.controller.messages.sendCipher(
          conversationId: _conversation.id,
          scheme: scheme,
          plainText: text,
          password: password,
          hint: hint,
        ),
        failedPreview: '[密文] ${scheme.label}',
        failedIcon: Icons.lock_outline,
      );

  /// Decodes one cipher message, asking for a password when needed.
  Future<void> _decodeOne(String messageId, CipherPayload payload) async {
    final CipherScheme? scheme = CipherScheme.fromWire(payload.scheme);
    if (scheme == null) {
      setState(() => _error = '不支持的密文格式：${payload.scheme}');
      return;
    }
    String? password;
    if (scheme.needsPassword) {
      password = await askCipherPassword(context, hint: payload.hint);
      if (password == null || !mounted) {
        return;
      }
    }
    try {
      final String text = await CipherCodec.decode(scheme, payload.data, password: password);
      if (password != null) {
        _lastCipherPassword = password;
      }
      if (mounted) {
        setState(() => _decodedCipher[messageId] = text);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '解码失败：$error');
      }
    }
  }

  /// One-click decode for every cipher message in view. Password-locked ones
  /// use [password] (or the last one that worked) and are skipped otherwise.
  Future<void> _decodeAll({String? password}) async {
    final String? key = password ?? _lastCipherPassword;
    int decoded = 0;
    int locked = 0;
    for (final MessageView message in _messages) {
      final CipherPayload? payload = _decrypted[message.id]?.cipher;
      if (payload == null || _decodedCipher.containsKey(message.id)) {
        continue;
      }
      final CipherScheme? scheme = CipherScheme.fromWire(payload.scheme);
      if (scheme == null) {
        continue;
      }
      if (scheme.needsPassword && key == null) {
        locked += 1;
        continue;
      }
      try {
        _decodedCipher[message.id] =
            await CipherCodec.decode(scheme, payload.data, password: key);
        decoded += 1;
        if (scheme.needsPassword) {
          _lastCipherPassword = key;
        }
      } on Object {
        locked += 1;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已解码 $decoded 条'
          '${locked == 0 ? '' : '，$locked 条需要口令（发送 /unlock 口令）'}',
        ),
      ),
    );
  }

  void _hideAllDecoded() => setState(_decodedCipher.clear);

  Future<void> _shareLocation() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    CurrentLocation? position;
    try {
      position = await _location.current();
    } on LocationException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
        if (error.canOpenSettings) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(error.message),
              action: SnackBarAction(
                label: '去设置',
                onPressed: () => unawaited(_location.openSettings()),
              ),
            ),
          );
        }
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '获取位置失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
    if (position == null || !mounted) {
      return;
    }
    final String? label = await confirmLocationToSend(context, position);
    if (label == null || !mounted) {
      return;
    }
    final CurrentLocation chosen = position;
    await _withSending(
      () async {
        await widget.controller.messages.sendLocation(
          conversationId: _conversation.id,
          latitude: chosen.latitude,
          longitude: chosen.longitude,
          accuracyMeters: chosen.accuracyMeters,
          label: label,
        );
        _ai.noteManualSend(_conversation.id);
      },
      failedPreview: '[位置] ${label.isEmpty ? '当前位置' : label}',
      failedIcon: Icons.location_on_outlined,
    );
  }

  Future<void> _recall(MessageView message) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('撤回这条消息？'),
        content: const Text('撤回后，双方都将看不到消息内容，服务器上的密文也会被删除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('撤回'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      final RecallResult result =
          await widget.controller.messages.recall(message.id);
      _applyRecall(result.id, result.recalledAt);
    } on ApiException catch (error) {
      if (mounted) {
        setState(
          () => _error = error.statusCode == 409
              ? '只能撤回 2 分钟内发送的消息'
              : error.toString(),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    }
  }

  void _startReply(MessageView message, DecryptedMessage decrypted) {
    String preview = decrypted.previewText;
    if (preview.length > ReplyReference.maxPreviewLength) {
      preview = '${preview.substring(0, ReplyReference.maxPreviewLength - 1)}…';
    }
    setState(
      () => _replyTo = _ReplyDraft(
        reference: ReplyReference(
          messageId: message.id,
          senderUserId: message.senderUserId,
          preview: preview,
        ),
        senderName: _senderName(message.senderUserId),
      ),
    );
  }

  Future<void> _sendBytes({
    required String name,
    required Uint8List bytes,
    String? mimeType,
  }) async {
    if (bytes.length > AppConfig.maxPlainFileBytes) {
      setState(
        () => _error =
            '文件过大：明文上限 ${fileSizeLabel(AppConfig.maxPlainFileBytes)}',
      );
      return;
    }
    final String resolved = mimeType ?? mimeTypeForFileName(name);
    final bool image = previewImageMimeTypes.contains(resolved);
    final bool video = previewVideoMimeTypes.contains(resolved);
    // The bytes stay in memory with the failed item so "resend" needs no re-pick.
    await _withSending(
      () async {
        await widget.controller.messages.sendFile(
          conversationId: _conversation.id,
          name: name,
          plaintext: bytes,
          mimeType: mimeType,
        );
        _ai.noteManualSend(_conversation.id);
      },
      failedPreview: '${image ? '[图片]' : video ? '[视频]' : '[文件]'} $name · ${fileSizeLabel(bytes.length)}',
      failedIcon: image
          ? Icons.image_outlined
          : video
              ? Icons.movie_outlined
              : Icons.insert_drive_file_outlined,
    );
  }

  Future<void> _chooseAttachment() async {
    final bool aiImages =
        _ai.settings.enabled && _ai.settings.imageConfigured;
    final bool library = _ai.media.isNotEmpty;
    final _Attachment? choice = await showModalBottomSheet<_Attachment>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('图片'),
              onTap: () => Navigator.pop(context, _Attachment.image),
            ),
            ListTile(
              leading: const Icon(Icons.movie_outlined),
              title: const Text('视频'),
              onTap: () => Navigator.pop(context, _Attachment.video),
            ),
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: const Text('文件'),
              onTap: () => Navigator.pop(context, _Attachment.file),
            ),
            ListTile(
              leading: const Icon(Icons.location_on_outlined),
              title: const Text('位置'),
              subtitle: const Text('发送当前所在位置'),
              onTap: () => Navigator.pop(context, _Attachment.location),
            ),
            ListTile(
              leading: const Icon(Icons.lock_outline),
              title: const Text('密文消息'),
              subtitle: const Text('双方都只看到乱码，需要解码才能查看'),
              onTap: () => Navigator.pop(context, _Attachment.cipher),
            ),
            if (aiImages)
              ListTile(
                leading: const Icon(Icons.auto_awesome),
                title: const Text('AI 生成图片'),
                onTap: () => Navigator.pop(context, _Attachment.aiImage),
              ),
            if (library)
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('从素材库发送'),
                onTap: () => Navigator.pop(context, _Attachment.mediaLibrary),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                '所有附件在本机加密后上传，单个不超过 '
                '${fileSizeLabel(AppConfig.maxPlainFileBytes)}。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) {
      return;
    }
    switch (choice) {
      case _Attachment.image:
        await _pickAndSend(FileType.image);
      case _Attachment.video:
        await _pickAndSend(FileType.video);
      case _Attachment.file:
        await _pickAndSend(FileType.any);
      case _Attachment.location:
        await _shareLocation();
      case _Attachment.cipher:
        await _composeCipher();
      case _Attachment.aiImage:
        await _generateAndSendImage();
      case _Attachment.mediaLibrary:
        await _sendFromLibrary();
    }
  }

  Future<void> _pickAndSend(FileType type) async {
    final FilePickerResult? result = await FilePicker.pickFiles(
      type: type,
      allowMultiple: false,
      withData: true,
    );
    if (result == null || !mounted) {
      return;
    }
    final PlatformFile selected = result.files.single;
    final Uint8List? bytes = selected.bytes;
    if (bytes == null) {
      setState(() => _error = '无法在内存中读取所选文件');
      return;
    }
    String mime = mimeTypeForFileName(selected.name);
    if (type == FileType.image && !previewImageMimeTypes.contains(mime)) {
      mime = sniffImageMimeType(bytes) ?? genericFileMimeType;
    }
    await _sendBytes(name: selected.name, bytes: bytes, mimeType: mime);
  }

  Future<void> _generateAndSendImage() async {
    final TextEditingController prompt = TextEditingController();
    final String? value = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('AI 生成图片'),
        content: TextField(
          controller: prompt,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          maxLength: 1000,
          decoration: const InputDecoration(
            hintText: '描述想要的画面，例如：夕阳下的海边小屋，水彩风格',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, prompt.text.trim()),
            child: const Text('生成'),
          ),
        ],
      ),
    );
    prompt.dispose();
    if (!mounted || value == null || value.isEmpty) {
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    Uint8List? bytes;
    try {
      bytes = await _ai.generateImage(value);
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
    if (!mounted || bytes == null) {
      return;
    }
    final Uint8List image = bytes;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('发送这张图片？'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360, maxWidth: 360),
          child: Image.memory(image, fit: BoxFit.contain),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('不发送'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('发送'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final String mime = sniffImageMimeType(image) ?? 'image/png';
    await _sendBytes(
      name: 'ai-image.${mime.split('/').last == 'jpeg' ? 'jpg' : mime.split('/').last}',
      bytes: image,
      mimeType: mime,
    );
  }

  Future<void> _sendFromLibrary() async {
    final MediaLibraryItem? item = await showModalBottomSheet<MediaLibraryItem>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            for (final MediaLibraryItem item in _ai.media)
              ListTile(
                leading: Icon(
                  item.kind == MediaKind.video
                      ? Icons.movie_outlined
                      : Icons.image_outlined,
                ),
                title: Text(item.name, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  item.description.isEmpty ? fileSizeLabel(item.size) : item.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(context, item),
              ),
          ],
        ),
      ),
    );
    if (item == null || !mounted) {
      return;
    }
    final Uint8List? bytes = await _ai.mediaBytes(item.id);
    if (!mounted) {
      return;
    }
    if (bytes == null) {
      setState(() => _error = '素材文件已不存在，请在素材库中重新添加');
      return;
    }
    await _sendBytes(name: item.name, bytes: bytes, mimeType: item.mimeType);
  }

  Future<void> _saveDecrypted(FileMessagePayload payload, Uint8List bytes) async {
    try {
      await widget.controller.messages.saveDecrypted(payload, bytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已校验并解密，保存操作已完成')),
        );
      }
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    }
  }

  Future<void> _download(FileMessagePayload payload) async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final Uint8List bytes =
          await widget.controller.messages.fetchDecryptedFile(payload);
      await _saveDecrypted(payload, bytes);
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  void _startCall(CallMediaType mediaType) {
    final String callId = const Uuid().v4();
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CallScreen(
          realtime: widget.controller.realtime,
          callId: callId,
          conversationId: _conversation.id,
          targetUserId: _conversation.otherUser!.id,
          displayName: _conversation.displayName,
          mediaType: mediaType,
          incoming: false,
        ),
      ),
    );
  }

  void _openCircle() {
    final ConversationCircle? circle = _conversation.circle;
    if (circle == null) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CircleDetailScreen(
          controller: widget.controller,
          circleId: circle.id,
        ),
      ),
    );
  }

  // ------------------------------------------------------------- AI

  Future<void> _requestAiDraft() async {
    try {
      await _ai.requestDraft(_conversation);
    } on Object {
      // The error is shown in the assistant strip.
    }
  }

  Future<void> _sendDraft(AiDraft draft) async {
    await _withSending(() => _ai.sendDraft(draft));
  }

  void _editDraft(AiDraft draft) {
    _composer.text = draft.text;
    _composer.selection =
        TextSelection.collapsed(offset: _composer.text.length);
    _ai.discardDraft(draft.conversationId);
  }

  Future<void> _openAiSheet() async {
    await _ai.ensureLoaded();
    if (!mounted) {
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) => _ConversationAiSheet(
        controller: widget.controller,
        conversation: _conversation,
      ),
    );
  }

  Future<void> _showMessageActions(
    MessageView message,
    DecryptedMessage? decrypted,
    bool mine,
  ) async {
    if (message.recalled) {
      return;
    }
    final bool readable = decrypted != null && decrypted.decryptable;
    final String? decodedCipher = _decodedCipher[message.id];
    final String? copyText = decrypted?.text ??
        decodedCipher ??
        decrypted?.cipher?.data ??
        decrypted?.location?.coordinatesLabel;
    final bool canGuess = !mine &&
        readable &&
        _ai.settings.enabled &&
        _ai.settings.chatConfigured;
    // Offered from slightly before the window ends; the server has the final say.
    final Duration age = DateTime.now().difference(message.createdAt.toLocal());
    final bool canRecall = mine && age < MessageView.recallWindow;
    final bool canEdit =
        mine && decrypted?.text != null && age < const Duration(hours: 24);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String? action = await showModalBottomSheet<String>(
      context: context,
      // The default cap (9/16 of the height) hides the delete actions on
      // short windows; let the sheet grow and scroll only when it must.
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxWidth: 560,
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (readable)
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('引用回复'),
                  onTap: () => Navigator.pop(context, 'reply'),
                ),
              if (copyText != null)
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: Text(
                    decrypted?.location != null
                        ? '复制坐标'
                        : decrypted?.cipher != null && decodedCipher == null
                            ? '复制密文'
                            : '复制',
                  ),
                  onTap: () => Navigator.pop(context, 'copy'),
                ),
              if (decrypted?.cipher != null && decodedCipher == null)
                ListTile(
                  leading: const Icon(Icons.key),
                  title: const Text('解码'),
                  onTap: () => Navigator.pop(context, 'decode'),
                ),
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('编辑'),
                  subtitle: const Text('24 小时内可编辑'),
                  onTap: () => Navigator.pop(context, 'edit'),
                ),
              if (canRecall)
                ListTile(
                  leading: const Icon(Icons.undo),
                  title: const Text('撤回'),
                  subtitle: const Text('2 分钟内可撤回，对方会看到撤回提示'),
                  onTap: () => Navigator.pop(context, 'recall'),
                ),
              if (canGuess)
                ListTile(
                  leading: const Icon(Icons.psychology_alt_outlined),
                  title: const Text('AI 猜测意图'),
                  subtitle: const Text('结果只保存在本机，对方看不到'),
                  onTap: () => Navigator.pop(context, 'intent'),
                ),
              const Divider(),
              ListTile(
                leading: Icon(Icons.delete_outline, color: colors.error),
                title: Text('删除（仅自己）', style: TextStyle(color: colors.error)),
                subtitle: const Text('你的所有设备都不再显示，对方不受影响'),
                onTap: () => Navigator.pop(context, 'delete-me'),
              ),
              if (mine)
                ListTile(
                  leading: Icon(Icons.delete_forever_outlined, color: colors.error),
                  title: Text('删除（双方）', style: TextStyle(color: colors.error)),
                  subtitle: const Text('你和对方都删除，不留提示'),
                  onTap: () => Navigator.pop(context, 'delete-all'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'reply':
        if (decrypted != null) {
          _startReply(message, decrypted);
          _composerFocus.requestFocus();
        }
      case 'copy':
        await Clipboard.setData(ClipboardData(text: copyText!));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已复制')),
          );
        }
      case 'decode':
        await _decodeOne(message.id, decrypted!.cipher!);
      case 'edit':
        await _editMessage(message, decrypted!);
      case 'recall':
        await _recall(message);
      case 'intent':
        try {
          await _ai.guessIntent(_conversation, message);
        } on Object {
          // Shown in the assistant strip.
        }
      case 'delete-me':
        await _deleteMessage(message, forEveryone: false);
      case 'delete-all':
        await _deleteMessage(message, forEveryone: true);
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((Duration timeStamp) {
      if (mounted && _scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    if (_routeSubscribed) {
      appRouteObserver.unsubscribe(this);
    }
    WidgetsBinding.instance.removeObserver(this);
    _ai.removeListener(_handleAiChange);
    unawaited(_subscription?.cancel());
    _composer.removeListener(_handleComposerChange);
    _composer.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _handleComposerChange() {
    final bool hasText = _composer.text.trim().isNotEmpty;
    if (hasText != _composerHasText) {
      setState(() => _composerHasText = hasText);
    }
  }

  void _insertEmoji(String emoji) {
    final TextSelection selection = _composer.selection;
    final String text = _composer.text;
    final int start = selection.isValid ? selection.start : text.length;
    final int end = selection.isValid ? selection.end : text.length;
    _composer.value = TextEditingValue(
      text: text.replaceRange(start, end, emoji),
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
  }

  void _emojiBackspace() {
    final String text = _composer.text;
    if (text.isEmpty) {
      return;
    }
    final List<int> runes = text.runes.toList()..removeLast();
    _composer.text = String.fromCharCodes(runes);
  }

  /// Enter sends on desktop and web; Shift+Enter inserts a newline.
  KeyEventResult _handleComposerKey(FocusNode node, KeyEvent event) {
    if (!(kIsWeb || AppConfig.isDesktop) ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.enter ||
        HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    unawaited(_sendText());
    return KeyEventResult.handled;
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final ConversationAiSettings aiSettings = _ai.settingsFor(_conversation.id);
    final bool aiReady = _ai.settings.enabled && _ai.settings.chatConfigured;
    final ChatColors chat = ChatColors.resolve(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: chat.background,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        titleSpacing: widget.embedded ? 20 : 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(_conversation.displayName, overflow: TextOverflow.ellipsis),
            Row(
              children: <Widget>[
                Icon(Icons.lock, size: 11, color: chat.meta),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    _isGroup
                        ? '圈子 · ${_memberNames.isEmpty ? _conversation.circle!.memberCount : _memberNames.length} 人 · 端到端加密'
                        : '@${_conversation.otherUser!.username} · 端到端加密',
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: chat.meta),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: 'AI 助手',
            onPressed: _openAiSheet,
            icon: Icon(
              aiSettings.anyEnabled ? Icons.smart_toy : Icons.smart_toy_outlined,
            ),
          ),
          if (_isGroup)
            IconButton(
              tooltip: '圈子资料',
              onPressed: _openCircle,
              icon: const Icon(Icons.info_outline),
            )
          else ...<Widget>[
            IconButton(
              tooltip: '音频通话',
              onPressed: () => _startCall(CallMediaType.audio),
              icon: const Icon(Icons.call_outlined),
            ),
            IconButton(
              tooltip: '视频通话',
              onPressed: () => _startCall(CallMediaType.video),
              icon: const Icon(Icons.videocam_outlined),
            ),
          ],
          PopupMenuButton<String>(
            tooltip: '更多',
            onSelected: (String value) {
              switch (value) {
                case 'decode':
                  unawaited(_decodeAll());
                case 'hide':
                  _hideAllDecoded();
                case 'tool':
                  unawaited(showDecodeTool(context));
                case 'help':
                  _showCommandHelp();
                case 'clear':
                  unawaited(_clearHistory());
              }
            },
            itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
              const PopupMenuItem<String>(
                value: 'decode',
                child: ListTile(leading: Icon(Icons.key), title: Text('一键解码')),
              ),
              if (_decodedCipher.isNotEmpty)
                const PopupMenuItem<String>(
                  value: 'hide',
                  child: ListTile(leading: Icon(Icons.visibility_off_outlined), title: Text('隐藏已解码')),
                ),
              const PopupMenuItem<String>(
                value: 'tool',
                child: ListTile(leading: Icon(Icons.build_outlined), title: Text('解码工具')),
              ),
              const PopupMenuItem<String>(
                value: 'help',
                child: ListTile(leading: Icon(Icons.terminal), title: Text('指令帮助')),
              ),
              const PopupMenuDivider(),
              PopupMenuItem<String>(
                value: 'clear',
                child: ListTile(
                  leading: Icon(Icons.delete_sweep_outlined, color: colors.error),
                  title: Text('清空聊天记录', style: TextStyle(color: colors.error)),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (_error != null)
            Material(
              color: colors.errorContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.error_outline, size: 18, color: colors.onErrorContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(color: colors.onErrorContainer, fontSize: 13),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => setState(() => _error = null),
                      icon: Icon(Icons.close, size: 18, color: colors.onErrorContainer),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: _buildMessages()),
          if (_sending) const LinearProgressIndicator(minHeight: 2),
          _buildAssistantStrip(aiSettings, aiReady),
          _buildReplyBar(),
          _buildComposer(aiReady),
          if (_emojiOpen)
            EmojiPanel(onSelected: _insertEmoji, onBackspace: _emojiBackspace),
        ],
      ),
    );
  }

  Widget _buildComposer(bool aiReady) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: SafeArea(
        top: false,
        bottom: !_emojiOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              IconButton(
                tooltip: _emojiOpen ? '键盘' : '表情',
                onPressed: () {
                  // The panel shrinks the list; keep the newest messages in
                  // view if the user was already reading them.
                  final bool atEnd = _scroll.hasClients &&
                      _scroll.position.maxScrollExtent - _scroll.offset < 120;
                  setState(() => _emojiOpen = !_emojiOpen);
                  if (atEnd) {
                    _scrollToEnd();
                  }
                  if (_emojiOpen) {
                    FocusScope.of(context).unfocus();
                  } else {
                    _composerFocus.requestFocus();
                  }
                },
                icon: Icon(_emojiOpen ? Icons.keyboard_outlined : Icons.emoji_emotions_outlined),
              ),
              Expanded(
                child: Focus(
                  onKeyEvent: _handleComposerKey,
                  child: TextField(
                    controller: _composer,
                    focusNode: _composerFocus,
                    minLines: 1,
                    maxLines: 6,
                    textInputAction: TextInputAction.newline,
                    onTap: () {
                      if (_emojiOpen) {
                        setState(() => _emojiOpen = false);
                      }
                    },
                    decoration: InputDecoration(
                      hintText: kIsWeb || AppConfig.isDesktop
                          ? '输入消息，Enter 发送，Shift+Enter 换行，/help 查看指令'
                          : '输入消息，/help 查看指令',
                      isDense: true,
                      fillColor: colors.surface,
                    ),
                  ),
                ),
              ),
              if (aiReady)
                IconButton(
                  tooltip: 'AI 帮我回',
                  onPressed: _sending || _ai.isBusy(_conversation.id) ? null : _requestAiDraft,
                  icon: const Icon(Icons.auto_awesome_outlined),
                ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                child: _composerHasText
                    ? Padding(
                        key: const ValueKey<String>('send'),
                        padding: const EdgeInsets.only(left: 4),
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(64, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          onPressed: _sending ? null : _sendText,
                          child: const Text('发送'),
                        ),
                      )
                    : IconButton(
                        key: const ValueKey<String>('more'),
                        tooltip: '图片、视频、文件、位置、密文',
                        onPressed: _sending ? null : _chooseAttachment,
                        icon: const Icon(Icons.add_circle_outline),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Status, errors and the pending draft, directly above the input bar.
  Widget _buildAssistantStrip(ConversationAiSettings aiSettings, bool aiReady) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final AiDraft? draft = _ai.draftFor(_conversation.id);
    final String? error = _ai.errorFor(_conversation.id);
    final bool busy = _ai.isBusy(_conversation.id);
    final bool paused = _ai.settings.paused;
    final List<Widget> children = <Widget>[];

    if (aiSettings.mode == AiReplyMode.auto && !_isGroup) {
      children.add(
        Row(
          children: <Widget>[
            Icon(
              paused ? Icons.pause_circle_outline : Icons.bolt,
              size: 16,
              color: paused ? colors.outline : colors.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                paused ? 'AI 自动回复已全部暂停' : 'AI 正在自动回复此会话（发出的消息会标注“AI 代回复”）',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
            TextButton(
              onPressed: () => _ai.setPaused(!paused),
              child: Text(paused ? '恢复' : '全部暂停'),
            ),
          ],
        ),
      );
    }
    if (busy) {
      children.add(
        const Row(
          children: <Widget>[
            SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('AI 正在思考…'),
          ],
        ),
      );
    }
    if (error != null) {
      children.add(
        Row(
          children: <Widget>[
            Icon(Icons.error_outline, size: 16, color: colors.error),
            const SizedBox(width: 6),
            Expanded(
              child: Text(error, style: TextStyle(color: colors.error, fontSize: 12)),
            ),
            IconButton(
              tooltip: '关闭',
              visualDensity: VisualDensity.compact,
              onPressed: () => _ai.clearError(_conversation.id),
              icon: const Icon(Icons.close, size: 16),
            ),
          ],
        ),
      );
    }
    if (draft != null) {
      children.add(_buildDraftCard(draft));
    }
    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    return Material(
      color: colors.secondaryContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }

  Widget _buildDraftCard(AiDraft draft) {
    final MediaLibraryItem? media = _ai.mediaById(draft.mediaId);
    final TextTheme text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            const Icon(Icons.edit_note, size: 18),
            const SizedBox(width: 6),
            Text('AI 草稿（审核后发送）', style: text.labelLarge),
          ],
        ),
        if (draft.notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(draft.notice!, style: text.labelSmall),
          ),
        if (draft.text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 120),
              child: SingleChildScrollView(child: SelectableText(draft.text)),
            ),
          ),
        if (draft.imagePrompt != null)
          Text('附带 AI 生成图片：${draft.imagePrompt}', style: text.bodySmall, maxLines: 2),
        if (media != null)
          Text('附带素材：${media.name}', style: text.bodySmall),
        Wrap(
          spacing: 4,
          children: <Widget>[
            FilledButton.tonalIcon(
              onPressed: _sending ? null : () => _sendDraft(draft),
              icon: const Icon(Icons.send, size: 16),
              label: const Text('发送'),
            ),
            if (draft.text.trim().isNotEmpty)
              TextButton(
                onPressed: () => _editDraft(draft),
                child: const Text('编辑后发送'),
              ),
            TextButton(
              onPressed: _ai.isBusy(_conversation.id) ? null : _requestAiDraft,
              child: const Text('重新生成'),
            ),
            TextButton(
              onPressed: () => _ai.discardDraft(_conversation.id),
              child: const Text('丢弃'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMessages() {
    if (_loading) {
      return const LoadingView(label: '正在加载并解密消息');
    }
    if (_messages.isEmpty && _failed.isEmpty) {
      return EmptyView(
        icon: Icons.mark_chat_unread_outlined,
        message: _isGroup
            ? '暂无消息。你只能看到加入圈子之后的群聊消息'
            : '暂无消息，发送第一条端到端加密消息吧',
      );
    }
    final int head = _nextCursor == null ? 0 : 1;
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
      itemCount: head + _messages.length + _failed.length,
      itemBuilder: (BuildContext context, int index) {
        if (index >= head + _messages.length) {
          return _failedBubble(_failed[index - head - _messages.length]);
        }
        if (_nextCursor != null && index == 0) {
          return Center(
            child: TextButton.icon(
              onPressed: _loadingOlder ? null : _loadOlder,
              icon: _loadingOlder
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_less),
              label: const Text('加载更早消息'),
            ),
          );
        }
        final int messageIndex = index - head;
        final MessageView message = _messages[messageIndex];
        final MessageView? previous =
            messageIndex == 0 ? null : _messages[messageIndex - 1];
        // A time divider when five minutes passed since the previous message.
        final bool showTime = previous == null ||
            message.createdAt.difference(previous.createdAt).inMinutes.abs() >= 5;
        return Column(
          children: <Widget>[
            if (showTime) _timeDivider(message.createdAt),
            _messageBubble(message, _decrypted[message.id]),
          ],
        );
      },
    );
  }

  Widget _timeDivider(DateTime at) {
    final ChatColors chat = ChatColors.resolve(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Text(
        compactDateTime(at),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: chat.meta),
      ),
    );
  }

  Widget _avatarFor(String userId) {
    final String? me = widget.controller.session?.user.id;
    final bool mine = userId == me;
    final String name = mine
        ? widget.controller.session!.user.displayName
        : _isGroup
            ? _memberNames[userId] ?? '成员'
            : _conversation.displayName;
    final int? version = mine
        ? widget.controller.session!.user.avatarVersion
        : _isGroup
            ? null
            : _conversation.otherUser?.avatarVersion;
    return UserAvatar(
      repository: widget.controller.avatars,
      userId: userId,
      avatarVersion: version,
      displayName: name,
      radius: 19,
    );
  }

  /// Bubble shape with a small pointer toward the sender's avatar.
  Widget _bubble({
    required bool mine,
    required Widget child,
    Color? color,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
  }) {
    final ChatColors chat = ChatColors.resolve(context);
    return Container(
      constraints: BoxConstraints(
        maxWidth: math.min(MediaQuery.sizeOf(context).width * 0.72, 560),
      ),
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? (mine ? chat.mine : chat.theirs),
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(mine ? 12 : 3),
          topRight: Radius.circular(mine ? 3 : 12),
          bottomLeft: const Radius.circular(12),
          bottomRight: const Radius.circular(12),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: mine ? chat.onMine : chat.onTheirs,
          fontSize: 15,
          height: 1.35,
        ),
        child: child,
      ),
    );
  }

  /// Row layout: avatar on the sender's side, bubble next to it.
  Widget _messageRow({
    required String senderUserId,
    required Widget bubble,
    Widget? footer,
    String? name,
    VoidCallback? onLongPress,
  }) {
    final bool mine = senderUserId == widget.controller.session?.user.id;
    final ChatColors chat = ChatColors.resolve(context);
    final Widget column = Flexible(
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: <Widget>[
          if (name != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 3, left: 2, right: 2),
              child: Text(
                name,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(color: chat.meta),
              ),
            ),
          GestureDetector(
            onLongPress: onLongPress,
            onSecondaryTap: onLongPress,
            child: bubble,
          ),
          if (footer != null)
            Padding(padding: const EdgeInsets.only(top: 3), child: footer),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: mine
            ? <Widget>[const SizedBox(width: 48), column, const SizedBox(width: 8), _avatarFor(senderUserId)]
            : <Widget>[_avatarFor(senderUserId), const SizedBox(width: 8), column, const SizedBox(width: 48)],
      ),
    );
  }

  Widget _failedBubble(_FailedSend item) {
    final String me = widget.controller.session?.user.id ?? '';
    final ColorScheme colors = Theme.of(context).colorScheme;
    return _messageRow(
      senderUserId: me,
      bubble: _bubble(
        mine: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(item.icon, size: 18),
            const SizedBox(width: 6),
            Flexible(child: Text(item.preview, maxLines: 4, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
      footer: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.error, size: 16, color: colors.error),
          const SizedBox(width: 4),
          Text('发送失败', style: TextStyle(color: colors.error, fontSize: 12)),
          TextButton(
            onPressed: _sending ? null : () => unawaited(_retry(item)),
            child: const Text('重发'),
          ),
          TextButton(
            onPressed: () => setState(() => _failed.remove(item)),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  Widget _messageBubble(MessageView message, DecryptedMessage? decrypted) {
    final bool mine = message.senderUserId == widget.controller.session?.user.id;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    if (message.recalled) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(
          child: Text(
            mine
                ? '你撤回了一条消息'
                : '${_senderName(message.senderUserId)} 撤回了一条消息',
            style: textTheme.labelSmall?.copyWith(color: colors.outline),
          ),
        ),
      );
    }
    final ChatColors chat = ChatColors.resolve(context);
    final String? intent = mine ? null : _ai.intentFor(_conversation.id, message.id);
    final ReplyReference? reply = decrypted?.reply;
    final String? text = decrypted?.text;
    final bool bigEmoji = text != null && reply == null && isEmojiOnly(text);
    final bool rich = decrypted?.file != null || decrypted?.location != null;

    final Widget content;
    if (decrypted == null) {
      content = const SizedBox.square(
        dimension: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (!decrypted.decryptable) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.lock_reset, size: 18, color: chat.meta),
          const SizedBox(width: 6),
          const Text('无法在此设备解密'),
        ],
      );
    } else if (text != null) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (reply != null) _quote(reply),
          Text(text, style: bigEmoji ? const TextStyle(fontSize: 44, height: 1.15) : null),
        ],
      );
    } else if (decrypted.cipher != null) {
      content = CipherMessageView(
        payload: decrypted.cipher!,
        decoded: _decodedCipher[message.id],
        onDecode: () => unawaited(_decodeOne(message.id, decrypted.cipher!)),
        onHide: () => setState(() => _decodedCipher.remove(message.id)),
      );
    } else if (decrypted.location != null) {
      content = LocationMessageCard(
        key: ValueKey<String>('location-${message.id}'),
        location: decrypted.location!,
      );
    } else if (decrypted.file != null) {
      content = _fileContent(decrypted.file!);
    } else {
      content = const Text('[不支持的消息]');
    }

    final List<Widget> meta = <Widget>[
      if (decrypted?.ai ?? false) ...<Widget>[
        Icon(Icons.smart_toy_outlined, size: 12, color: colors.primary),
        const SizedBox(width: 2),
        Text('AI 代回复', style: textTheme.labelSmall?.copyWith(color: colors.primary)),
        const SizedBox(width: 6),
      ],
      if (message.editedAt != null) ...<Widget>[
        Text('已编辑', style: textTheme.labelSmall?.copyWith(color: chat.meta)),
        const SizedBox(width: 6),
      ],
      if (mine)
        Text(_receiptLabel(message.receipt), style: textTheme.labelSmall?.copyWith(color: chat.meta)),
      if (intent != null)
        Flexible(
          child: Text(
            '意图：$intent',
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelSmall?.copyWith(color: colors.tertiary),
          ),
        ),
    ];

    return _messageRow(
      senderUserId: message.senderUserId,
      name: _isGroup && !mine ? _memberNames[message.senderUserId] ?? '已退出的成员' : null,
      onLongPress: () => _showMessageActions(message, decrypted, mine),
      bubble: bigEmoji
          ? Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: content)
          : _bubble(
              mine: mine,
              color: rich ? chat.theirs : null,
              padding: rich
                  ? const EdgeInsets.fromLTRB(10, 10, 10, 6)
                  : const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: content,
            ),
      footer: meta.isEmpty ? null : Row(mainAxisSize: MainAxisSize.min, children: meta),
    );
  }

  Widget _quote(ReplyReference reply) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // The original may be recalled since; never show its old preview then.
    final bool originalRecalled = _messages.any(
      (MessageView m) => m.id == reply.messageId && m.recalled,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.6),
        border: Border(left: BorderSide(color: colors.primary, width: 3)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        originalRecalled
            ? '引用的消息已撤回'
            : '${_senderName(reply.senderUserId)}：${reply.preview}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }

  Widget _buildReplyBar() {
    final _ReplyDraft? draft = _replyTo;
    if (draft == null) {
      return const SizedBox.shrink();
    }
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.reply, size: 16, color: colors.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '回复 ${draft.senderName}：${draft.reference.preview}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          IconButton(
            tooltip: '取消引用',
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _replyTo = null),
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  String _receiptLabel(MessageReceiptView receipt) {
    final int? recipients = receipt.recipientCount;
    final int? read = receipt.readCount;
    if (_isGroup && recipients != null && read != null) {
      if (recipients == 0) {
        return '已发送';
      }
      return read == recipients ? '全部已读' : '$read/$recipients 已读';
    }
    return switch (receipt.status) {
      MessageReceiptStatus.sent => '已发送',
      MessageReceiptStatus.delivered => '已送达',
      MessageReceiptStatus.read => '已读',
    };
  }

  Widget _fileContent(FileMessagePayload file) {
    if (file.isImage) {
      return EncryptedImageView(
        key: ValueKey<String>('image-${file.fileId}'),
        messages: widget.controller.messages,
        payload: file,
        onSave: _saveDecrypted,
      );
    }
    if (file.isVideo) {
      return EncryptedVideoTile(
        key: ValueKey<String>('video-${file.fileId}'),
        messages: widget.controller.messages,
        payload: file,
        onSave: _saveDecrypted,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.insert_drive_file_outlined),
            const SizedBox(width: 8),
            Flexible(child: Text(file.name, overflow: TextOverflow.ellipsis)),
          ],
        ),
        Text(fileSizeLabel(file.plainSize)),
        const SizedBox(height: 4),
        FilledButton.tonalIcon(
          onPressed: _sending ? null : () => _download(file),
          icon: const Icon(Icons.download),
          label: const Text('校验、解密并保存'),
        ),
        const Text(
          '文件在内存中处理；大文件可能占用较多内存。',
          style: TextStyle(fontSize: 11),
        ),
      ],
    );
  }
}

/// Per-conversation assistant switches.
final class _ConversationAiSheet extends StatefulWidget {
  const _ConversationAiSheet({
    required this.controller,
    required this.conversation,
  });

  final AppController controller;
  final ConversationView conversation;

  @override
  State<_ConversationAiSheet> createState() => _ConversationAiSheetState();
}

final class _ConversationAiSheetState extends State<_ConversationAiSheet> {
  late ConversationAiSettings _value;
  bool _saving = false;
  String? _error;

  AiAssistantService get _ai => widget.controller.ai;

  @override
  void initState() {
    super.initState();
    _value = _ai.settingsFor(widget.conversation.id);
  }

  Future<void> _update(ConversationAiSettings next) async {
    setState(() {
      _value = next;
      _saving = true;
      _error = null;
    });
    try {
      await _ai.updateConversation(widget.conversation.id, next);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final AiSettings global = _ai.settings;
    final bool ready = global.enabled && global.chatConfigured;
    final bool group = widget.conversation.isGroup;
    final TextTheme text = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('AI 助手 · ${widget.conversation.displayName}', style: text.titleMedium),
            const SizedBox(height: 6),
            if (!ready)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('尚未启用 AI 助手'),
                  subtitle: const Text('先在“我的 → AI 助手”里选择服务商、填写 API Key 和模型'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.of(context)
                      ..pop()
                      ..push<void>(
                        MaterialPageRoute<void>(
                          builder: (BuildContext context) =>
                              AiSettingsScreen(controller: widget.controller),
                        ),
                      );
                  },
                ),
              ),
            if (global.paused)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.pause_circle_outline),
                  title: const Text('所有自动操作已暂停'),
                  trailing: TextButton(
                    onPressed: () async {
                      await _ai.setPaused(false);
                      if (mounted) {
                        setState(() {});
                      }
                    },
                    child: const Text('恢复'),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text('自动回复', style: text.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<AiReplyMode>(
              segments: <ButtonSegment<AiReplyMode>>[
                const ButtonSegment<AiReplyMode>(
                  value: AiReplyMode.off,
                  label: Text('关闭'),
                ),
                const ButtonSegment<AiReplyMode>(
                  value: AiReplyMode.review,
                  label: Text('审核发送'),
                ),
                ButtonSegment<AiReplyMode>(
                  value: AiReplyMode.auto,
                  label: const Text('自动发送'),
                  enabled: !group,
                ),
              ],
              selected: <AiReplyMode>{_value.mode},
              onSelectionChanged: _saving
                  ? null
                  : (Set<AiReplyMode> selection) =>
                      _update(_value.copyWith(mode: selection.single)),
            ),
            const SizedBox(height: 6),
            Text(
              group
                  ? '圈子群聊只支持审核后发送，避免 AI 在群里刷屏。'
                  : switch (_value.mode) {
                      AiReplyMode.off => '收到消息时不生成回复。仍可点输入框旁的 ✨ 手动让 AI 帮你写。',
                      AiReplyMode.review =>
                        '收到消息后 AI 写好草稿，显示在输入框上方，你确认或修改后再发。',
                      AiReplyMode.auto =>
                        'AI 直接替你回复，消息标注“AI 代回复”。每分钟最多 '
                            '${global.maxAutoRepliesPerMinute} 条；连续 '
                            '${AiAssistantService.maxConsecutiveAutoReplies} 条后转为草稿；'
                            '对方消息若也是 AI 发的，只生成草稿，不会两个 AI 互相回复。',
                    },
              style: text.bodySmall,
            ),
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _value.intentNotes,
              onChanged: _saving
                  ? null
                  : (bool value) => _update(_value.copyWith(intentNotes: value)),
              title: const Text('意图猜测说明'),
              subtitle: const Text('在收到的消息下方用一行小字说明对方意图。只保存在本机，对方看不到；每条消息调用一次 AI，会产生费用。'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _value.allowImages,
              onChanged: _saving || !global.imageConfigured
                  ? null
                  : (bool value) => _update(_value.copyWith(allowImages: value)),
              title: const Text('回复时可以附带 AI 生成的图片'),
              subtitle: Text(
                global.imageConfigured ? '由 AI 判断是否需要；生成图片较慢、费用较高。' : '需要先在 AI 设置中填写图片模型。',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _value.allowMedia,
              onChanged: _saving || _ai.media.isEmpty
                  ? null
                  : (bool value) => _update(_value.copyWith(allowMedia: value)),
              title: const Text('回复时可以从素材库挑图片或视频'),
              subtitle: Text(
                _ai.media.isEmpty
                    ? '素材库为空，可在 AI 设置中添加。'
                    : 'AI 只看到素材的文字描述。素材可能被自动发给对方，请只放可以公开的内容。',
              ),
            ),
            if (_error != null)
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
      ),
    );
  }
}
