import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../models/ai_models.dart';
import '../models/message_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/ai_client.dart';
import '../state/app_controller.dart';
import '../widgets/ai_config_dialogs.dart';
import '../widgets/common_widgets.dart';

final class AiSettingsScreen extends StatefulWidget {
  const AiSettingsScreen({required this.controller, super.key});

  final AppController controller;

  @override
  State<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

final class _AiSettingsScreenState extends State<AiSettingsScreen> {
  final GlobalKey<FormState> _form = GlobalKey<FormState>();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  final TextEditingController _chatModel = TextEditingController();
  final TextEditingController _imageModel = TextEditingController();
  final TextEditingController _persona = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _testing = false;
  bool _showKey = false;
  bool _enabled = false;
  String _providerId = 'openai';
  int _maxPerMinute = 3;
  int _context = 12;
  String? _message;
  bool _messageIsError = false;

  AiAssistantService get _ai => widget.controller.ai;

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
    final AiSettings settings = _ai.settings;
    _enabled = settings.enabled;
    _providerId = settings.providerId;
    _baseUrl.text = settings.baseUrl;
    _apiKey.text = settings.apiKey;
    _chatModel.text = settings.chatModel;
    _imageModel.text = settings.imageModel;
    _persona.text = settings.persona;
    _maxPerMinute = settings.maxAutoRepliesPerMinute;
    _context = settings.contextMessages;
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  void _applyPreset(String id) {
    final AiProviderPreset preset = AiProviderPreset.byId(id);
    setState(() {
      _providerId = id;
      if (id != 'custom') {
        _baseUrl.text = preset.baseUrl;
        _chatModel.text = preset.chatModel;
        _imageModel.text = preset.imageModel;
      }
    });
  }

  AiSettings _draft() => _ai.settings.copyWith(
        enabled: _enabled,
        providerId: _providerId,
        baseUrl: _baseUrl.text.trim(),
        apiKey: _apiKey.text.trim(),
        chatModel: _chatModel.text.trim(),
        imageModel: _imageModel.text.trim(),
        persona: _persona.text.trim().isEmpty
            ? AiSettings.defaultPersona
            : _persona.text.trim(),
        maxAutoRepliesPerMinute: _maxPerMinute,
        contextMessages: _context,
      );

  Future<bool> _save({bool quiet = false}) async {
    if (!(_form.currentState?.validate() ?? false)) {
      return false;
    }
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      await _ai.saveSettings(_draft());
      if (mounted && !quiet) {
        setState(() {
          _message = '已保存（只保存在这台设备上）';
          _messageIsError = false;
        });
      }
      return true;
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _message = error.toString();
          _messageIsError = true;
        });
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _test() async {
    if (!await _save(quiet: true)) {
      return;
    }
    setState(() {
      _testing = true;
      _message = null;
    });
    try {
      final String reply = await _ai.testConnection();
      if (mounted) {
        setState(() {
          _message = '连接成功，模型回复：$reply';
          _messageIsError = false;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _message = error.toString();
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _import() async {
    if (await showAiImportDialog(context, _ai) && mounted) {
      await _load();
      if (mounted) {
        setState(() {
          _message = '已导入并保存。启用 AI 助手后可用于会话代回复';
          _messageIsError = false;
        });
      }
    }
  }

  Future<void> _addMedia() async {
    final FilePickerResult? result = await FilePicker.pickFiles(
      type: FileType.media,
      allowMultiple: false,
      withData: true,
    );
    if (result == null || !mounted) {
      return;
    }
    final PlatformFile file = result.files.single;
    final Uint8List? bytes = file.bytes;
    if (bytes == null) {
      _showSnack('无法读取所选文件');
      return;
    }
    String mime = mimeTypeForFileName(file.name);
    if (mime == genericFileMimeType) {
      mime = sniffImageMimeType(bytes) ?? genericFileMimeType;
    }
    final String? description = await _askDescription(
      title: '描述这个素材',
      initial: '',
    );
    if (description == null || !mounted) {
      return;
    }
    try {
      await _ai.addMedia(
        name: file.name,
        bytes: bytes,
        mimeType: mime,
        description: description,
      );
    } on Object catch (error) {
      _showSnack(error.toString());
    }
  }

  Future<String?> _askDescription({
    required String title,
    required String initial,
  }) async {
    final TextEditingController editor = TextEditingController(text: initial);
    final String? value = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: editor,
          autofocus: true,
          maxLength: 200,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: '例如：我家猫咪打哈欠的照片，适合表示困了、晚安',
            helperText: 'AI 只看这段描述来决定什么时候发它',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, editor.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    editor.dispose();
    return value;
  }

  void _showSnack(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  @override
  void dispose() {
    _ai.removeListener(_refresh);
    _baseUrl.dispose();
    _apiKey.dispose();
    _chatModel.dispose();
    _imageModel.dispose();
    _persona.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final AiProviderPreset preset = AiProviderPreset.byId(_providerId);
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 助手'),
        actions: <Widget>[
          IconButton(
            tooltip: '导入配置',
            onPressed: _loading ? null : _import,
            icon: const Icon(Icons.download_outlined),
          ),
          IconButton(
            tooltip: '导出配置',
            onPressed: _loading ? null : () => showAiExportDialog(context, _draft()),
            icon: const Icon(Icons.upload_outlined),
          ),
        ],
      ),
      body: _loading
          ? const LoadingView(label: '正在读取本机设置')
          : Form(
              key: _form,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  Card(
                    color: colors.secondaryContainer,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text(
                        '隐私说明：AI 需要读取解密后的聊天内容。启用后，相关会话的消息会从这台设备'
                        '直接发送给你选择的 AI 服务商处理，不经过 MYChat 服务器。'
                        'API Key、设置、意图说明和素材库只保存在这台设备上，换设备需要重新设置。'
                        '对方发给你的内容也会被发送给 AI 服务商，请确认对方可以接受。',
                      ),
                    ),
                  ),
                  SwitchListTile(
                    value: _enabled,
                    onChanged: (bool value) => setState(() => _enabled = value),
                    title: const Text('启用 AI 助手'),
                    subtitle: const Text('启用后，可在每个会话右上角的机器人图标里单独设置'),
                  ),
                  SwitchListTile(
                    value: _ai.settings.paused,
                    onChanged: (bool value) => _ai.setPaused(value),
                    secondary: const Icon(Icons.pause_circle_outline),
                    title: const Text('一键暂停全部自动操作'),
                    subtitle: const Text('暂停自动发送、自动草稿和意图说明；手动“AI 帮我回”仍可用'),
                  ),
                  const Divider(height: 24),
                  Text('AI 服务', style: text.titleSmall),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _providerId,
                    decoration: const InputDecoration(
                      labelText: '服务商',
                    ),
                    items: AiProviderPreset.all
                        .map(
                          (AiProviderPreset item) => DropdownMenuItem<String>(
                            value: item.id,
                            child: Text(item.label),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (String? value) {
                      if (value != null) {
                        _applyPreset(value);
                      }
                    },
                  ),
                  if (preset.note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 4),
                      child: Text(preset.note, style: text.bodySmall),
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _baseUrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: '接口地址（OpenAI 兼容）',
                      hintText: 'https://api.openai.com/v1',
                    ),
                    validator: (String? value) => !_enabled &&
                            (value == null || value.trim().isEmpty)
                        ? null
                        : AiClient.validateBaseUrl(value ?? ''),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _apiKey,
                    obscureText: !_showKey,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: preset.requiresApiKey ? 'API Key' : 'API Key（可留空）',
                      suffixIcon: IconButton(
                        tooltip: _showKey ? '隐藏' : '显示',
                        onPressed: () => setState(() => _showKey = !_showKey),
                        icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility),
                      ),
                    ),
                    validator: (String? value) => _enabled &&
                            preset.requiresApiKey &&
                            (value == null || value.trim().isEmpty)
                        ? '请填写 API Key'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _chatModel,
                    decoration: const InputDecoration(
                      labelText: '聊天模型',
                      helperText: '模型名称以服务商文档为准，可以直接修改',
                    ),
                    validator: (String? value) =>
                        _enabled && (value == null || value.trim().isEmpty)
                            ? '请填写模型名称'
                            : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _imageModel,
                    decoration: const InputDecoration(
                      labelText: '图片模型（可留空）',
                      helperText: '留空则不使用 AI 生成图片',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _persona,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: 500,
                    decoration: const InputDecoration(
                      labelText: '回复风格',
                      helperText: '告诉 AI 用什么语气、注意什么',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('每个会话每分钟最多自动回复 $_maxPerMinute 条', style: text.bodyMedium),
                  Slider(
                    value: _maxPerMinute.toDouble(),
                    min: 1,
                    max: 10,
                    divisions: 9,
                    label: '$_maxPerMinute',
                    onChanged: (double value) =>
                        setState(() => _maxPerMinute = value.round()),
                  ),
                  Text('每次参考最近 $_context 条消息', style: text.bodyMedium),
                  Slider(
                    value: _context.toDouble(),
                    min: 4,
                    max: 40,
                    divisions: 36,
                    label: '$_context',
                    onChanged: (double value) =>
                        setState(() => _context = value.round()),
                  ),
                  if (_message != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _message!,
                        style: TextStyle(
                          color: _messageIsError ? colors.error : colors.primary,
                        ),
                      ),
                    ),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: FilledButton(
                          onPressed: _saving || _testing ? null : _save,
                          child: Text(_saving ? '正在保存…' : '保存'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _saving || _testing || !_enabled ? null : _test,
                          child: Text(_testing ? '正在测试…' : '保存并测试连接'),
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 32),
                  Row(
                    children: <Widget>[
                      Expanded(child: Text('素材库', style: text.titleSmall)),
                      FilledButton.tonalIcon(
                        onPressed: _addMedia,
                        icon: const Icon(Icons.add),
                        label: const Text('添加图片/视频'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '会话里开启“可以从素材库挑选”后，AI 会根据文字描述挑选合适的素材随回复发出。'
                    '素材可能被自动发给对方，请只放可以公开的内容。'
                    '${_ai.mediaPersistent ? '' : '网页版的素材只在本次打开期间保留。'}'
                    '单个不超过 ${fileSizeLabel(AppConfig.maxPlainFileBytes)}。',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  if (_ai.media.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('素材库为空'),
                    ),
                  for (final MediaLibraryItem item in _ai.media)
                    Card(
                      child: ListTile(
                        leading: Icon(
                          item.kind == MediaKind.video
                              ? Icons.movie_outlined
                              : Icons.image_outlined,
                        ),
                        title: Text(item.name, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${item.description.isEmpty ? '（无描述）' : item.description}'
                          ' · ${fileSizeLabel(item.size)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: PopupMenuButton<String>(
                          onSelected: (String action) async {
                            if (action == 'edit') {
                              final String? value = await _askDescription(
                                title: '修改描述',
                                initial: item.description,
                              );
                              if (value != null) {
                                await _ai.updateMediaDescription(item.id, value);
                              }
                            } else if (action == 'delete') {
                              await _ai.removeMedia(item.id);
                            }
                          },
                          itemBuilder: (BuildContext context) =>
                              const <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(value: 'edit', child: Text('修改描述')),
                            PopupMenuItem<String>(value: 'delete', child: Text('删除')),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
