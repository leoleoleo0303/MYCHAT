import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/message_models.dart';
import '../services/cipher_codec.dart';
import '../theme/app_theme.dart';

/// Help text for the slash commands typed into the chat composer.
const String cipherCommandHelp = '''
/b64 内容        以 Base64 密文发送
/hex 内容        以十六进制密文发送
/rot13 内容      以 ROT13 密文发送（汉字同样轮换）
/morse 内容      以摩斯码发送
/rev 内容        倒序发送
/lock 口令 内容  口令加密发送（对方需输入口令）
/decode          一键解码本会话的全部密文
/unlock 口令     用口令解码本会话的口令加密消息
/dec 文本        本地解码任意文本（自动识别格式，不发送）
/help            显示本帮助''';

/// Bubble body for a cipher message: gibberish until decoded.
final class CipherMessageView extends StatelessWidget {
  const CipherMessageView({
    required this.payload,
    required this.decoded,
    required this.onDecode,
    required this.onHide,
    super.key,
  });

  final CipherPayload payload;

  /// Plain text once decoded on this device, otherwise null.
  final String? decoded;
  final VoidCallback onDecode;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final CipherScheme? scheme = CipherScheme.fromWire(payload.scheme);
    final TextTheme text = Theme.of(context).textTheme;
    final ChatColors chat = ChatColors.resolve(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 360),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(decoded == null ? Icons.lock : Icons.lock_open, size: 15, color: chat.meta),
              const SizedBox(width: 4),
              Text(
                '密文 · ${scheme?.label ?? payload.scheme}',
                style: text.labelSmall?.copyWith(color: chat.meta),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (decoded != null)
            SelectableText(decoded!)
          else
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: chat.cipher,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                payload.data,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.3),
              ),
            ),
          if (payload.hint != null && decoded == null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('提示：${payload.hint}', style: text.labelSmall),
            ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 4,
            children: <Widget>[
              if (decoded == null)
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: onDecode,
                  icon: const Icon(Icons.key, size: 16),
                  label: const Text('解码'),
                )
              else
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: onHide,
                  icon: const Icon(Icons.visibility_off_outlined, size: 16),
                  label: const Text('隐藏'),
                ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () async {
                  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
                  await Clipboard.setData(ClipboardData(text: decoded ?? payload.data));
                  messenger.showSnackBar(
                    SnackBar(content: Text(decoded == null ? '密文已复制' : '明文已复制')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

typedef CipherDraft = ({CipherScheme scheme, String text, String? password, String? hint});

/// Composes a cipher message. Returns null when cancelled.
Future<CipherDraft?> composeCipherMessage(BuildContext context, {String initialText = ''}) =>
    showDialog<CipherDraft>(
      context: context,
      builder: (BuildContext context) => _CipherComposeDialog(initialText: initialText),
    );

final class _CipherComposeDialog extends StatefulWidget {
  const _CipherComposeDialog({required this.initialText});

  final String initialText;

  @override
  State<_CipherComposeDialog> createState() => _CipherComposeDialogState();
}

final class _CipherComposeDialogState extends State<_CipherComposeDialog> {
  late final TextEditingController _text = TextEditingController(text: widget.initialText);
  final TextEditingController _password = TextEditingController();
  final TextEditingController _hint = TextEditingController();
  CipherScheme _scheme = CipherScheme.base64;
  String _preview = '';

  @override
  void initState() {
    super.initState();
    _text.addListener(_updatePreview);
    _updatePreview();
  }

  @override
  void dispose() {
    _text.dispose();
    _password.dispose();
    _hint.dispose();
    super.dispose();
  }

  Future<void> _updatePreview() async {
    if (_scheme.needsPassword || _text.text.isEmpty) {
      setState(() => _preview = _scheme.needsPassword ? '（发送时用口令加密）' : '');
      return;
    }
    final String value = await CipherCodec.encode(_scheme, _text.text);
    if (mounted) {
      setState(() => _preview = value);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('发送密文消息'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final CipherScheme scheme in CipherScheme.values)
                      ChoiceChip(
                        label: Text(scheme.label),
                        selected: _scheme == scheme,
                        onSelected: (_) {
                          setState(() => _scheme = scheme);
                          _updatePreview();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _text,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 6,
                  decoration: const InputDecoration(labelText: '明文内容'),
                ),
                if (_scheme.needsPassword) ...<Widget>[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: '口令（请通过其他方式告诉对方）'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _hint,
                    decoration: const InputDecoration(labelText: '口令提示（可选，会明文显示）'),
                  ),
                ],
                const SizedBox(height: 12),
                Text('对方和你看到的效果：', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 4),
                Text(
                  _preview,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (_text.text.trim().isEmpty ||
                  (_scheme.needsPassword && _password.text.isEmpty)) {
                return;
              }
              Navigator.pop(context, (
                scheme: _scheme,
                text: _text.text,
                password: _scheme.needsPassword ? _password.text : null,
                hint: _hint.text.trim().isEmpty ? null : _hint.text.trim(),
              ));
            },
            child: const Text('发送'),
          ),
        ],
      );
}

/// Asks for a password; returns null when cancelled.
Future<String?> askCipherPassword(BuildContext context, {String? hint}) {
  final TextEditingController controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('输入口令'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (hint != null) Text('提示：$hint'),
          TextField(
            controller: controller,
            autofocus: true,
            obscureText: true,
            onSubmitted: (String value) => Navigator.pop(context, value),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const Text('解码'),
        ),
      ],
    ),
  );
}

/// Local decoder: paste anything, see what it decodes to. Nothing is sent.
Future<void> showDecodeTool(BuildContext context, {String initial = ''}) => showDialog<void>(
      context: context,
      builder: (BuildContext context) => _DecodeToolDialog(initial: initial),
    );

final class _DecodeToolDialog extends StatefulWidget {
  const _DecodeToolDialog({required this.initial});

  final String initial;

  @override
  State<_DecodeToolDialog> createState() => _DecodeToolDialogState();
}

final class _DecodeToolDialogState extends State<_DecodeToolDialog> {
  late final TextEditingController _input = TextEditingController(text: widget.initial);
  final TextEditingController _password = TextEditingController();
  CipherScheme? _scheme;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initial.isNotEmpty) {
      _run();
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _error = null;
      _result = null;
    });
    try {
      if (_scheme == null) {
        final ({CipherScheme scheme, String text})? detected =
            await CipherCodec.detect(_input.text);
        setState(() {
          _result = detected == null ? '' : '[${detected.scheme.label}] ${detected.text}';
        });
      } else {
        final String text = await CipherCodec.decode(
          _scheme!,
          _input.text,
          password: _password.text,
        );
        setState(() => _result = text);
      }
    } on Object catch (error) {
      setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('解码工具'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    ChoiceChip(
                      label: const Text('自动识别'),
                      selected: _scheme == null,
                      onSelected: (_) => setState(() => _scheme = null),
                    ),
                    for (final CipherScheme scheme in CipherScheme.values)
                      ChoiceChip(
                        label: Text(scheme.label),
                        selected: _scheme == scheme,
                        onSelected: (_) => setState(() => _scheme = scheme),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _input,
                  minLines: 3,
                  maxLines: 8,
                  decoration: const InputDecoration(labelText: '粘贴要解码的文本'),
                ),
                if (_scheme?.needsPassword ?? false) ...<Widget>[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: '口令'),
                  ),
                ],
                const SizedBox(height: 10),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                if (_result != null) SelectableText(_result!),
                const SizedBox(height: 10),
                Text(cipherCommandHelp, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          FilledButton(onPressed: _run, child: const Text('解码')),
        ],
      );
}
