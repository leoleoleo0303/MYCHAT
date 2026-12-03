import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/ai_models.dart';
import '../services/ai_assistant_service.dart';

/// Lets the user paste a provider configuration (this app's export, an
/// OpenAI-style JSON, or `KEY=VALUE` lines) and saves it. Returns true when
/// settings changed.
Future<bool> showAiImportDialog(
  BuildContext context,
  AiAssistantService ai,
) async {
  await ai.ensureLoaded();
  if (!context.mounted) {
    return false;
  }
  final bool? saved = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => _AiImportDialog(ai: ai),
  );
  return saved ?? false;
}

final class _AiImportDialog extends StatefulWidget {
  const _AiImportDialog({required this.ai});

  final AiAssistantService ai;

  @override
  State<_AiImportDialog> createState() => _AiImportDialogState();
}

final class _AiImportDialogState extends State<_AiImportDialog> {
  final TextEditingController _source = TextEditingController();
  AiSettings? _parsed;
  String? _error;
  bool _saving = false;

  static const String _example = 'OPENAI_BASE_URL=https://api.deepseek.com/v1\n'
      'OPENAI_API_KEY=sk-...\n'
      'OPENAI_MODEL=deepseek-chat';

  @override
  void initState() {
    super.initState();
    _source.addListener(_parse);
  }

  void _parse() {
    final String text = _source.text;
    setState(() {
      if (text.trim().isEmpty) {
        _parsed = null;
        _error = null;
        return;
      }
      try {
        _parsed = widget.ai.settings.importFrom(text);
        _error = null;
      } on FormatException catch (error) {
        _parsed = null;
        _error = error.message;
      } on Object catch (error) {
        _parsed = null;
        _error = '无法解析：$error';
      }
    });
  }

  Future<void> _paste() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String? text = data?.text;
    if (text != null && text.trim().isNotEmpty) {
      _source.text = text;
    }
  }

  Future<void> _save() async {
    final AiSettings? parsed = _parsed;
    if (parsed == null) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.ai.saveSettings(parsed);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final AiSettings? parsed = _parsed;
    return AlertDialog(
      title: const Text('导入 AI 配置'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '支持本应用导出的 JSON、OpenAI 风格 JSON（base_url / api_key / model），'
                '或环境变量格式的 KEY=VALUE 行。',
                style: text.bodySmall,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _source,
                minLines: 4,
                maxLines: 8,
                autocorrect: false,
                enableSuggestions: false,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const InputDecoration(
                  hintText: _example,
                  alignLabelWithHint: true,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _paste,
                  icon: const Icon(Icons.content_paste, size: 18),
                  label: const Text('从剪贴板粘贴'),
                ),
              ),
              if (_error != null)
                Text(_error!, style: TextStyle(color: colors.error)),
              if (parsed != null)
                Card(
                  color: colors.secondaryContainer.withValues(alpha: 0.5),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('将导入：', style: text.labelLarge),
                        const SizedBox(height: 4),
                        Text('服务商：${AiProviderPreset.byId(parsed.providerId).label}'),
                        Text('地址：${parsed.baseUrl}'),
                        Text('模型：${parsed.chatModel.isEmpty ? '（未设置）' : parsed.chatModel}'),
                        Text('API Key：${maskApiKey(parsed.apiKey)}'),
                        if (parsed.imageModel.isNotEmpty) Text('图片模型：${parsed.imageModel}'),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: parsed == null || _saving ? null : _save,
          child: Text(_saving ? '正在保存…' : '导入并保存'),
        ),
      ],
    );
  }
}

/// Shows the current configuration as JSON with a copy button. The API key
/// is left out unless the user explicitly includes it.
Future<void> showAiExportDialog(BuildContext context, AiSettings settings) =>
    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => _AiExportDialog(settings: settings),
    );

final class _AiExportDialog extends StatefulWidget {
  const _AiExportDialog({required this.settings});

  final AiSettings settings;

  @override
  State<_AiExportDialog> createState() => _AiExportDialogState();
}

final class _AiExportDialogState extends State<_AiExportDialog> {
  bool _includeKey = false;

  @override
  Widget build(BuildContext context) {
    final String json = widget.settings.exportJson(includeKey: _includeKey);
    return AlertDialog(
      title: const Text('导出 AI 配置'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                json,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _includeKey,
              onChanged: (bool value) => setState(() => _includeKey = value),
              title: const Text('包含 API Key'),
              subtitle: const Text('只在你自己的设备之间传递时打开'),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: json));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已复制到剪贴板')),
              );
              Navigator.of(context).pop();
            }
          },
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('复制'),
        ),
      ],
    );
  }
}

String maskApiKey(String key) {
  final String value = key.trim();
  if (value.isEmpty) {
    return '（未设置）';
  }
  if (value.length <= 8) {
    return '••••';
  }
  return '${value.substring(0, 4)}••••${value.substring(value.length - 4)}';
}
