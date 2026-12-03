import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../services/backup_archive.dart';
import '../services/backup_platform.dart';
import '../state/app_controller.dart';
import '../widgets/backup_widgets.dart';

final class AuthScreen extends StatefulWidget {
  const AuthScreen({required this.controller, super.key});

  final AppController controller;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

final class _AuthScreenState extends State<AuthScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _username = TextEditingController();
  final TextEditingController _displayName = TextEditingController();
  final TextEditingController _password = TextEditingController();
  late final TextEditingController _deviceName;
  bool _registering = false;
  bool _hidePassword = true;
  bool _checkingBackup = false;

  @override
  void initState() {
    super.initState();
    _deviceName = TextEditingController(text: AppConfig.defaultDeviceName);
  }

  @override
  void dispose() {
    _username.dispose();
    _displayName.dispose();
    _password.dispose();
    _deviceName.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    if (_registering) {
      await widget.controller.register(
        username: _username.text,
        displayName: _displayName.text,
        password: _password.text,
        deviceName: _deviceName.text,
      );
      return;
    }
    if (_checkingBackup) {
      return;
    }
    final String username = _username.text.trim().toLowerCase();
    BackupFile? restoreFrom;
    if (!await widget.controller.hasDeviceKeys(username)) {
      setState(() => _checkingBackup = true);
      final ({BackupFile file, BackupHeader header})? found;
      try {
        found = await _findAutomaticBackup(username);
      } finally {
        if (mounted) {
          setState(() => _checkingBackup = false);
        }
      }
      if (!mounted) {
        return;
      }
      final RestoreChoice? choice = await showRestorePrompt(
        context,
        username: username,
        folder: widget.controller.backup.automaticFolder,
        found: found?.header,
        foundLabel: found?.file.label,
      );
      switch (choice) {
        case null:
          return;
        case RestoreChoice.newDevice:
          break;
        case RestoreChoice.useFound:
          restoreFrom = found?.file;
        case RestoreChoice.pickFile:
          restoreFrom = await widget.controller.backup.pickFile();
          if (restoreFrom == null) {
            return;
          }
      }
    }
    await widget.controller.login(
      username: _username.text,
      password: _password.text,
      deviceName: _deviceName.text,
      restoreFrom: restoreFrom,
    );
  }

  /// An automatic backup this install can read, with its header. Errors
  /// (no permission, damaged file) count as "none found".
  Future<({BackupFile file, BackupHeader header})?> _findAutomaticBackup(
    String username,
  ) async {
    try {
      final BackupFile? file =
          await widget.controller.backup.findAutomatic(username);
      if (file == null) {
        return null;
      }
      final BackupHeader header = await widget.controller.backup.inspect(file);
      return header.username == username ? (file: file, header: header) : null;
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget form = AnimatedBuilder(
              animation: widget.controller,
              builder: (BuildContext context, Widget? child) => _formCard(context),
            );
            if (constraints.maxWidth >= 900) {
              return Row(
                children: <Widget>[
                  const Expanded(child: _BrandPanel()),
                  SizedBox(
                    width: 540,
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(40),
                        child: form,
                      ),
                    ),
                  ),
                ],
              );
            }
            return DecoratedBox(
              decoration: const BoxDecoration(gradient: _brandGradient),
              child: SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Column(
                        children: <Widget>[
                          const _Logo(size: 64),
                          const SizedBox(height: 12),
                          Text(
                            'MYChat',
                            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '端到端加密的跨平台聊天',
                            style: TextStyle(color: Colors.white.withValues(alpha: 0.85)),
                          ),
                          const SizedBox(height: 24),
                          form,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );

  Widget _formCard(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool busy = widget.controller.busy;
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 26, 24, 18),
        child: AutofillGroup(
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  _registering ? '创建账户' : '欢迎回来',
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  _registering ? '注册后自动登录，并在本机生成设备密钥' : '登录你的 MYChat 账户',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const <ButtonSegment<bool>>[
                    ButtonSegment<bool>(value: false, label: Text('登录')),
                    ButtonSegment<bool>(value: true, label: Text('注册')),
                  ],
                  selected: <bool>{_registering},
                  onSelectionChanged: busy
                      ? null
                      : (Set<bool> value) => setState(() => _registering = value.first),
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: _username,
                  enabled: !busy,
                  autofillHints: const <String>[AutofillHints.username],
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: '用户名',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  validator: (String? value) => RegExp(
                    r'^[a-z0-9_]{3,32}$',
                  ).hasMatch(value?.trim().toLowerCase() ?? '')
                      ? null
                      : '请输入 3–32 位字母、数字或下划线',
                ),
                if (_registering) ...<Widget>[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _displayName,
                    enabled: !busy,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: '显示名称',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                    validator: (String? value) {
                      final int length = value?.trim().length ?? 0;
                      return length >= 1 && length <= 64 ? null : '显示名称长度应为 1–64 个字符';
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: _password,
                  enabled: !busy,
                  obscureText: _hidePassword,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  autofillHints: <String>[
                    _registering ? AutofillHints.newPassword : AutofillHints.password,
                  ],
                  decoration: InputDecoration(
                    labelText: '密码',
                    helperText: _registering ? '至少 12 个字符' : null,
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      tooltip: _hidePassword ? '显示密码' : '隐藏密码',
                      onPressed: () => setState(() => _hidePassword = !_hidePassword),
                      icon: Icon(
                        _hidePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                      ),
                    ),
                  ),
                  validator: (String? value) {
                    final int length = value?.length ?? 0;
                    if (_registering && length < 12) {
                      return '注册密码至少 12 个字符';
                    }
                    return length > 0 ? null : '请输入密码';
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _deviceName,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: '设备名称',
                    prefixIcon: Icon(Icons.devices_outlined),
                  ),
                  validator: (String? value) {
                    final int length = value?.trim().length ?? 0;
                    return length >= 1 && length <= 80 ? null : '设备名称长度应为 1–80 个字符';
                  },
                ),
                if (widget.controller.error != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      widget.controller.error!,
                      style: TextStyle(color: theme.colorScheme.onErrorContainer),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: busy || _checkingBackup ? null : _submit,
                  child: busy
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_registering ? '注册并登录' : '登录'),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(Icons.shield_outlined, size: 14, color: theme.colorScheme.outline),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        '设备私钥只保存在本机，服务器无法读取消息内容',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const LinearGradient _brandGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: <Color>[Color(0xFF07C160), Color(0xFF0A9F8F), Color(0xFF1F6FD1)],
);

final class _Logo extends StatelessWidget {
  const _Logo({this.size = 56});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(size * 0.3),
          border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
        ),
        child: Icon(Icons.forum_rounded, color: Colors.white, size: size * 0.56),
      );
}

final class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  static const List<(IconData, String, String)> _features = <(IconData, String, String)>[
    (Icons.lock_outline, '端到端加密', '文字、图片、文件、位置只有收发双方能解开'),
    (Icons.key_outlined, '密文消息', 'Base64、摩斯码、口令加密，一键解码'),
    (Icons.map_outlined, '位置与地图', '图形地图预览，点开全屏查看'),
    (Icons.auto_awesome_outlined, 'AI 助手', '填入 API Key 即可对话，还能代回复'),
    (Icons.music_note_outlined, '音乐', '全格式本地播放，在线搜索免费音乐'),
    (Icons.devices_outlined, '全平台', 'Android、iOS、网页、Windows、Linux'),
  ];

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: const BoxDecoration(gradient: _brandGradient),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(48),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const _Logo(size: 64),
                    const SizedBox(height: 20),
                    const Text(
                      'MYChat',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 36,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '安全、简洁的跨平台聊天',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.88),
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 32),
                    for (final (IconData icon, String title, String detail) in _features)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(icon, color: Colors.white, size: 20),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    detail,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.8),
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
