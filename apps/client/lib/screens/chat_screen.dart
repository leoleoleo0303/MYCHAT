import 'dart:async';

import 'package:file_picker/file_picker.dart';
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
import '../state/app_controller.dart';
import '../state/app_route_observer.dart';
import '../widgets/common_widgets.dart';
import '../widgets/media_widgets.dart';
import '../widgets/user_avatar.dart';
import 'ai_settings_screen.dart';
import 'call_screen.dart';
import 'circle_detail_screen.dart';

final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.controller,
    required this.conversation,
    super.key,
  });

  final AppController controller;
  final ConversationView conversation;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

enum _Attachment { image, video, file, aiImage, mediaLibrary }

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
    } else if (event is CircleChangedNotification &&
        event.circleId == _conversation.circle?.id) {
      unawaited(_loadMembers());
    }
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

  /// Runs a send action with the shared busy indicator and error banner.
  Future<bool> _withSending(Future<void> Function() action) async {
    if (_sending) {
      return false;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await action();
      await _syncLatest();
      return true;
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _sendText() async {
    final String text = _composer.text;
    if (text.trim().isEmpty) {
      return;
    }
    final bool sent = await _withSending(() async {
      await widget.controller.messages.sendText(
        conversationId: _conversation.id,
        text: text,
      );
      _ai.noteManualSend(_conversation.id);
    });
    if (sent && mounted) {
      _composer.clear();
    }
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
    await _withSending(() async {
      await widget.controller.messages.sendFile(
        conversationId: _conversation.id,
        name: name,
        plaintext: bytes,
        mimeType: mimeType,
      );
      _ai.noteManualSend(_conversation.id);
    });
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
            border: OutlineInputBorder(),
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
    final String? text = decrypted?.text;
    final bool canGuess = !mine &&
        decrypted != null &&
        decrypted.decryptable &&
        _ai.settings.enabled &&
        _ai.settings.chatConfigured;
    if (text == null && !canGuess) {
      return;
    }
    final String? action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (text != null)
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('复制'),
                onTap: () => Navigator.pop(context, 'copy'),
              ),
            if (canGuess)
              ListTile(
                leading: const Icon(Icons.psychology_alt_outlined),
                title: const Text('AI 猜测意图'),
                subtitle: const Text('结果只保存在本机，对方看不到'),
                onTap: () => Navigator.pop(context, 'intent'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) {
      return;
    }
    if (action == 'copy' && text != null) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已复制')),
        );
      }
    } else if (action == 'intent') {
      try {
        await _ai.guessIntent(_conversation, message);
      } on Object {
        // Shown in the assistant strip.
      }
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
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final ConversationAiSettings aiSettings = _ai.settingsFor(_conversation.id);
    final bool aiReady = _ai.settings.enabled && _ai.settings.chatConfigured;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: <Widget>[
            if (_isGroup)
              const CircleAvatar(radius: 18, child: Icon(Icons.groups_outlined))
            else
              UserAvatar(
                repository: widget.controller.avatars,
                userId: _conversation.otherUser!.id,
                avatarVersion: _conversation.otherUser!.avatarVersion,
                displayName: _conversation.displayName,
                radius: 18,
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(_conversation.displayName, overflow: TextOverflow.ellipsis),
                  Text(
                    _isGroup
                        ? '圈子 · ${_memberNames.isEmpty ? _conversation.circle!.memberCount : _memberNames.length} 人'
                        : '@${_conversation.otherUser!.username}',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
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
        ],
      ),
      body: Column(
        children: <Widget>[
          Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                children: <Widget>[
                  Icon(Icons.lock_outline, size: 16),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'e2ee-v1 端到端加密（MVP 静态设备密钥协议，不是 Signal）',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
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
          Expanded(child: _buildMessages()),
          if (_sending) const LinearProgressIndicator(),
          _buildAssistantStrip(aiSettings, aiReady),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  IconButton(
                    tooltip: '图片、视频、文件',
                    onPressed: _sending ? null : _chooseAttachment,
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                  if (aiReady)
                    IconButton(
                      tooltip: 'AI 帮我回',
                      onPressed: _sending || _ai.isBusy(_conversation.id)
                          ? null
                          : _requestAiDraft,
                      icon: const Icon(Icons.auto_awesome_outlined),
                    ),
                  Expanded(
                    child: TextField(
                      controller: _composer,
                      enabled: !_sending,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.newline,
                      decoration: const InputDecoration(
                        hintText: '输入消息（UTF-8 ≤ 16 KiB）',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: '发送',
                    onPressed: _sending ? null : _sendText,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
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
    if (_messages.isEmpty) {
      return EmptyView(
        icon: Icons.mark_chat_unread_outlined,
        message: _isGroup
            ? '暂无消息。你只能看到加入圈子之后的群聊消息'
            : '暂无消息，发送第一条端到端加密消息吧',
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      itemCount: _messages.length + (_nextCursor == null ? 0 : 1),
      itemBuilder: (BuildContext context, int index) {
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
        final int messageIndex = index - (_nextCursor == null ? 0 : 1);
        final MessageView message = _messages[messageIndex];
        return _messageBubble(message, _decrypted[message.id]);
      },
    );
  }

  Widget _messageBubble(MessageView message, DecryptedMessage? decrypted) {
    final bool mine = message.senderUserId == widget.controller.session?.user.id;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String? intent = mine ? null : _ai.intentFor(_conversation.id, message.id);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        crossAxisAlignment:
            mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: <Widget>[
          if (_isGroup && !mine)
            Padding(
              padding: const EdgeInsets.only(left: 6, top: 4),
              child: Text(
                _memberNames[message.senderUserId] ?? '已退出的成员',
                style: textTheme.labelSmall,
              ),
            ),
          GestureDetector(
            onLongPress: () => _showMessageActions(message, decrypted, mine),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 520),
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              decoration: BoxDecoration(
                color: mine ? colors.primaryContainer : colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (decrypted == null)
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (!decrypted.decryptable)
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.lock_reset, size: 18),
                        SizedBox(width: 6),
                        Text('无法在此设备解密'),
                      ],
                    )
                  else if (decrypted.text != null)
                    // Plain Text so long-press opens the menu (copy / intent).
                    Text(decrypted.text!)
                  else if (decrypted.file != null)
                    _fileContent(decrypted.file!),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (decrypted?.ai ?? false) ...<Widget>[
                        Icon(Icons.smart_toy_outlined, size: 13, color: colors.primary),
                        const SizedBox(width: 3),
                        Text(
                          'AI 代回复',
                          style: textTheme.labelSmall?.copyWith(color: colors.primary),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        compactDateTime(message.createdAt),
                        style: textTheme.labelSmall,
                      ),
                      if (mine) ...<Widget>[
                        const SizedBox(width: 8),
                        Text(_receiptLabel(message.receipt), style: textTheme.labelSmall),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (intent != null)
            Container(
              constraints: const BoxConstraints(maxWidth: 520),
              padding: const EdgeInsets.only(left: 6, bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.psychology_alt_outlined, size: 14, color: colors.tertiary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '意图：$intent',
                      style: textTheme.labelSmall?.copyWith(color: colors.tertiary),
                    ),
                  ),
                ],
              ),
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
