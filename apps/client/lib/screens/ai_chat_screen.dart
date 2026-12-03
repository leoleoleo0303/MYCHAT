import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_config.dart';
import '../models/ai_models.dart';
import '../models/auth_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/ai_client.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/ai_config_dialogs.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';
import 'ai_settings_screen.dart';

/// Direct chat with the user's own AI provider. Messages go from this device
/// to the provider; the history stays on this device.
final class AiChatScreen extends StatefulWidget {
  const AiChatScreen({required this.controller, this.embedded = false, super.key});

  final AppController controller;
  final bool embedded;

  @override
  State<AiChatScreen> createState() => _AiChatScreenState();
}

final class _AiChatScreenState extends State<AiChatScreen> {
  final TextEditingController _input = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  final ScrollController _scroll = ScrollController();
  late final FocusNode _inputFocus = FocusNode(onKeyEvent: _handleKey);
  List<AiChatTurn> _turns = <AiChatTurn>[];
  bool _loading = true;
  bool _waiting = false;
  bool _savingSetup = false;
  bool _showKey = false;
  String _setupProvider = 'deepseek';
  String? _setupError;

  AiAssistantService get _ai => widget.controller.ai;

  static const List<String> _starters = <String>[
    '帮我写一段生日祝福',
    '把这句话翻译成英文：今天天气真好',
    '推荐几首适合学习时听的纯音乐',
    '用三句话解释什么是端到端加密',
  ];

  @override
  void initState() {
    super.initState();
    _ai.addListener(_refresh);
    unawaited(_load());
  }

  void _refresh() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load() async {
    await _ai.ensureLoaded();
    final List<AiChatTurn> history = await _ai.loadChatHistory();
    if (!mounted) {
      return;
    }
    final AiSettings settings = _ai.settings;
    if (settings.apiKey.isEmpty && settings.providerId != 'custom') {
      _setupProvider = settings.providerId;
    }
    setState(() {
      _turns = history;
      _loading = false;
    });
    _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!(kIsWeb || AppConfig.isDesktop) ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.enter ||
        HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    unawaited(_send());
    return KeyEventResult.handled;
  }

  Future<void> _send([String? preset]) async {
    final String text = (preset ?? _input.text).trim();
    if (text.isEmpty || _waiting) {
      return;
    }
    _input.clear();
    setState(() {
      _turns = <AiChatTurn>[
        ..._turns,
        AiChatTurn(role: 'user', content: text, at: DateTime.now()),
      ];
      _waiting = true;
    });
    _scrollToEnd();
    await _ask();
  }

  Future<void> _ask() async {
    AiChatTurn reply;
    try {
      final String answer = await _ai.chatDirect(_turns);
      reply = AiChatTurn(role: 'assistant', content: answer, at: DateTime.now());
    } on Object catch (error) {
      reply = AiChatTurn(
        role: 'assistant',
        content: error is AiException ? error.message : error.toString(),
        at: DateTime.now(),
        failed: true,
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _turns = <AiChatTurn>[..._turns, reply];
      _waiting = false;
    });
    _scrollToEnd();
    unawaited(_persist());
  }

  Future<void> _retry() async {
    if (_waiting || _turns.isEmpty || !_turns.last.failed) {
      return;
    }
    setState(() {
      _turns = _turns.sublist(0, _turns.length - 1);
      _waiting = true;
    });
    await _ask();
  }

  Future<void> _persist() async {
    try {
      await _ai.saveChatHistory(_turns);
    } on Object {
      // History is a convenience; the chat keeps working without it.
    }
  }

  Future<void> _clear() async {
    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: const Text('清空 AI 对话？'),
            content: const Text('只删除这台设备上的对话记录。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('清空'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _turns = <AiChatTurn>[]);
    await _persist();
  }

  Future<void> _saveSetup() async {
    final AiProviderPreset preset = AiProviderPreset.byId(_setupProvider);
    final String key = _apiKey.text.trim();
    if (preset.requiresApiKey && key.isEmpty) {
      setState(() => _setupError = '请填写 API Key');
      return;
    }
    setState(() {
      _savingSetup = true;
      _setupError = null;
    });
    try {
      await _ai.saveSettings(
        _ai.settings.copyWith(
          providerId: preset.id,
          baseUrl: preset.baseUrl,
          chatModel: preset.chatModel,
          imageModel: preset.imageModel,
          apiKey: key,
        ),
      );
      _apiKey.clear();
    } on Object catch (error) {
      _setupError = error.toString();
    } finally {
      if (mounted) {
        setState(() => _savingSetup = false);
      }
    }
  }

  Future<void> _openSettings() => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) =>
              AiSettingsScreen(controller: widget.controller),
        ),
      );

  void _copy(String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)),
    );
  }

  @override
  void dispose() {
    _ai.removeListener(_refresh);
    _input.dispose();
    _apiKey.dispose();
    _scroll.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AiSettings settings = _ai.settings;
    final ChatColors chat = ChatColors.resolve(context);
    return Scaffold(
      backgroundColor: chat.background,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        titleSpacing: widget.embedded ? 20 : 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text('AI 助手'),
            Text(
              settings.chatReady
                  ? '${AiProviderPreset.byId(settings.providerId).label} · ${settings.chatModel}'
                  : '未配置',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: chat.meta),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '导入配置',
            onPressed: () => showAiImportDialog(context, _ai),
            icon: const Icon(Icons.download_outlined),
          ),
          IconButton(
            tooltip: 'AI 设置',
            onPressed: _openSettings,
            icon: const Icon(Icons.tune),
          ),
          if (_turns.isNotEmpty)
            IconButton(
              tooltip: '清空对话',
              onPressed: _waiting ? null : _clear,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: _loading
          ? const LoadingView(label: '正在读取对话')
          : !settings.chatReady
              ? _setup(context)
              : Column(
                  children: <Widget>[
                    Expanded(
                      child: _turns.isEmpty ? _welcome(context) : _list(context, chat),
                    ),
                    _composer(context),
                  ],
                ),
    );
  }

  Widget _setup(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final AiProviderPreset preset = AiProviderPreset.byId(_setupProvider);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Center(
                    child: InitialAvatar(
                      seed: 'ai',
                      label: 'AI',
                      icon: Icons.auto_awesome,
                      color: Color(0xFF7C5CFC),
                      size: 56,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('连接你的 AI', textAlign: TextAlign.center, style: text.titleLarge),
                  const SizedBox(height: 6),
                  Text(
                    '选择服务商并填写 API Key 就能开始对话。Key 只保存在这台设备上，'
                    '对话内容从本机直接发给服务商，不经过 MyWechat 服务器。',
                    textAlign: TextAlign.center,
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 18),
                  DropdownButtonFormField<String>(
                    initialValue: _setupProvider,
                    decoration: const InputDecoration(labelText: '服务商'),
                    items: AiProviderPreset.all
                        .where((AiProviderPreset item) => item.id != 'custom')
                        .map(
                          (AiProviderPreset item) => DropdownMenuItem<String>(
                            value: item.id,
                            child: Text(item.label),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (String? value) {
                      if (value != null) {
                        setState(() => _setupProvider = value);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _apiKey,
                    obscureText: !_showKey,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => _saveSetup(),
                    decoration: InputDecoration(
                      labelText: preset.requiresApiKey ? 'API Key' : 'API Key（可留空）',
                      helperText: '模型：${preset.chatModel}（之后可在设置中修改）',
                      suffixIcon: IconButton(
                        tooltip: _showKey ? '隐藏' : '显示',
                        onPressed: () => setState(() => _showKey = !_showKey),
                        icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility),
                      ),
                    ),
                  ),
                  if (_setupError != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      _setupError!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _savingSetup ? null : _saveSetup,
                    child: Text(_savingSetup ? '正在保存…' : '保存并开始对话'),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => showAiImportDialog(context, _ai),
                          icon: const Icon(Icons.content_paste_go, size: 18),
                          label: const Text('粘贴导入'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _openSettings,
                          icon: const Icon(Icons.tune, size: 18),
                          label: const Text('自定义接口'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _welcome(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const InitialAvatar(
                seed: 'ai',
                label: 'AI',
                icon: Icons.auto_awesome,
                color: Color(0xFF7C5CFC),
                size: 56,
              ),
              const SizedBox(height: 12),
              Text('有什么可以帮你？', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: _starters
                    .map(
                      (String item) => ActionChip(
                        label: Text(item),
                        onPressed: () => _send(item),
                      ),
                    )
                    .toList(growable: false),
              ),
            ],
          ),
        ),
      );

  Widget _list(BuildContext context, ChatColors chat) => ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        itemCount: _turns.length + (_waiting ? 1 : 0),
        itemBuilder: (BuildContext context, int index) {
          if (index >= _turns.length) {
            return _bubble(
              context,
              chat,
              AiChatTurn(role: 'assistant', content: '', at: _epoch),
              typing: true,
            );
          }
          final AiChatTurn turn = _turns[index];
          return _bubble(
            context,
            chat,
            turn,
            canRetry: turn.failed && index == _turns.length - 1 && !_waiting,
          );
        },
      );

  static final DateTime _epoch = DateTime.utc(2000);

  Widget _bubble(
    BuildContext context,
    ChatColors chat,
    AiChatTurn turn, {
    bool typing = false,
    bool canRetry = false,
  }) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool mine = turn.mine;
    final Color background = turn.failed
        ? colors.errorContainer
        : mine
            ? chat.mine
            : chat.theirs;
    final Color foreground = turn.failed
        ? colors.onErrorContainer
        : mine
            ? chat.onMine
            : chat.onTheirs;
    final Widget content = typing
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: chat.meta),
              ),
              const SizedBox(width: 8),
              Text('正在思考…', style: TextStyle(color: chat.meta)),
            ],
          )
        : SelectableText(
            turn.content,
            style: TextStyle(color: foreground, fontSize: 15, height: 1.4),
          );
    final Widget bubble = GestureDetector(
      onLongPress: typing ? null : () => _copy(turn.content),
      onSecondaryTap: typing ? null : () => _copy(turn.content),
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * (widget.embedded ? 0.5 : 0.75),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(10),
        ),
        child: content,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!mine) ...<Widget>[
            const InitialAvatar(
              seed: 'ai',
              label: 'AI',
              icon: Icons.auto_awesome,
              color: Color(0xFF7C5CFC),
              size: 36,
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: <Widget>[
                bubble,
                if (canRetry)
                  TextButton.icon(
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('重试'),
                  ),
              ],
            ),
          ),
          if (mine) ...<Widget>[
            const SizedBox(width: 8),
            _selfAvatar(),
          ],
        ],
      ),
    );
  }

  Widget _selfAvatar() {
    final SessionData? session = widget.controller.session;
    if (session == null) {
      return const SizedBox(width: 36);
    }
    return UserAvatar(
      repository: widget.controller.avatars,
      userId: session.user.id,
      avatarVersion: session.user.avatarVersion,
      displayName: session.user.displayName,
      radius: 18,
    );
  }

  Widget _composer(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _input,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 6,
                  textInputAction: kIsWeb || AppConfig.isDesktop
                      ? TextInputAction.newline
                      : TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: InputDecoration(
                    hintText: kIsWeb || AppConfig.isDesktop
                        ? '问点什么… Enter 发送，Shift+Enter 换行'
                        : '问点什么…',
                    fillColor: colors.surface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: _input,
                builder: (BuildContext context, Widget? child) => IconButton.filled(
                  tooltip: '发送',
                  onPressed: _waiting || _input.text.trim().isEmpty ? null : _send,
                  icon: const Icon(Icons.arrow_upward),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
