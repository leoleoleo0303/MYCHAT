import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../state/app_controller.dart';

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
    } else {
      await widget.controller.login(
        username: _username.text,
        password: _password.text,
        deviceName: _deviceName.text,
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: AnimatedBuilder(
                      animation: widget.controller,
                      builder: (BuildContext context, Widget? child) => Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Icon(
                              Icons.forum_rounded,
                              size: 56,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _registering ? '创建 MyWechat 账户' : '登录 MyWechat',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '设备私钥仅保存在本机，不会发送到服务器。',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 24),
                            TextFormField(
                              controller: _username,
                              enabled: !widget.controller.busy,
                              autofillHints: const <String>[AutofillHints.username],
                              decoration: const InputDecoration(
                                labelText: '用户名',
                                prefixIcon: Icon(Icons.person_outline),
                                border: OutlineInputBorder(),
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
                                enabled: !widget.controller.busy,
                                decoration: const InputDecoration(
                                  labelText: '显示名称',
                                  prefixIcon: Icon(Icons.badge_outlined),
                                  border: OutlineInputBorder(),
                                ),
                                validator: (String? value) {
                                  final int length = value?.trim().length ?? 0;
                                  return length >= 1 && length <= 64
                                      ? null
                                      : '显示名称长度应为 1–64 个字符';
                                },
                              ),
                            ],
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _password,
                              enabled: !widget.controller.busy,
                              obscureText: _hidePassword,
                              autofillHints: <String>[
                                _registering
                                    ? AutofillHints.newPassword
                                    : AutofillHints.password,
                              ],
                              decoration: InputDecoration(
                                labelText: '密码',
                                prefixIcon: const Icon(Icons.lock_outline),
                                border: const OutlineInputBorder(),
                                suffixIcon: IconButton(
                                  onPressed: () => setState(
                                    () => _hidePassword = !_hidePassword,
                                  ),
                                  icon: Icon(
                                    _hidePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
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
                              enabled: !widget.controller.busy,
                              decoration: const InputDecoration(
                                labelText: '设备名称',
                                prefixIcon: Icon(Icons.devices_outlined),
                                border: OutlineInputBorder(),
                              ),
                              validator: (String? value) {
                                final int length = value?.trim().length ?? 0;
                                return length >= 1 && length <= 80
                                    ? null
                                    : '设备名称长度应为 1–80 个字符';
                              },
                            ),
                            if (widget.controller.error != null) ...<Widget>[
                              const SizedBox(height: 12),
                              Text(
                                widget.controller.error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ],
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: widget.controller.busy ? null : _submit,
                              child: widget.controller.busy
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(_registering ? '注册并登录' : '登录'),
                            ),
                            TextButton(
                              onPressed: widget.controller.busy
                                  ? null
                                  : () => setState(
                                        () => _registering = !_registering,
                                      ),
                              child: Text(
                                _registering ? '已有账户？返回登录' : '没有账户？创建账户',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
