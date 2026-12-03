import 'dart:async';

import 'package:flutter/material.dart';

import '../services/backup_archive.dart';
import '../services/backup_platform.dart';
import '../services/local_backup_service.dart';
import '../services/vault_crypto.dart';
import '../state/app_controller.dart';

enum RestoreChoice { useFound, pickFile, newDevice }

String formatBackupTime(DateTime value) {
  final DateTime local = value.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// Asked before a password login on an install that has no device keys for
/// [username]. [found] is an automatic backup this install can read.
Future<RestoreChoice?> showRestorePrompt(
  BuildContext context, {
  required String username,
  required String folder,
  BackupHeader? found,
  String? foundLabel,
}) =>
    showDialog<RestoreChoice>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const Icon(Icons.settings_backup_restore),
        title: const Text('恢复聊天记录和设置？'),
        content: SingleChildScrollView(
          child: Text(
            found != null
                ? '找到 $username 的加密备份（${formatBackupTime(found.createdAt)}）：\n'
                    '$foundLabel\n\n'
                    '恢复后继续使用备份里的设备密钥，以前的消息、设置和 AI 数据都会回来。'
                    '备份用登录密码解锁。'
                : '这台设备上还没有 $username 的设备密钥。\n\n'
                    '如果以前在 MYChat 里备份过，选择备份文件（MYChat-$username.mychat，'
                    '默认在 $folder）即可恢复以前的消息、设置和 AI 数据。\n\n'
                    '不恢复也能登录，但这台设备会成为新设备，看不到以前的加密消息。',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(RestoreChoice.newDevice),
            child: const Text('作为新设备登录'),
          ),
          if (found != null)
            TextButton(
              onPressed: () => Navigator.of(context).pop(RestoreChoice.pickFile),
              child: const Text('选择其他文件'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              found != null ? RestoreChoice.useFound : RestoreChoice.pickFile,
            ),
            child: Text(found != null ? '恢复' : '选择备份文件'),
          ),
        ],
      ),
    );

Future<String?> askPassword(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确定',
}) async {
  final TextEditingController controller = TextEditingController();
  try {
    return await showDialog<String>(
      context: context,
      builder: (BuildContext context) {
        bool hidden = true;
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) => AlertDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(message),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  obscureText: hidden,
                  autofillHints: const <String>[AutofillHints.password],
                  decoration: InputDecoration(
                    labelText: '登录密码',
                    suffixIcon: IconButton(
                      tooltip: hidden ? '显示密码' : '隐藏密码',
                      onPressed: () => setState(() => hidden = !hidden),
                      icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
                    ),
                  ),
                  onSubmitted: (String value) =>
                      Navigator.of(context).pop(value.isEmpty ? null : value),
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context)
                    .pop(controller.text.isEmpty ? null : controller.text),
                child: Text(confirmLabel),
              ),
            ],
          ),
        );
      },
    );
  } finally {
    controller.dispose();
  }
}

/// Status and actions for local encrypted backups (profile page).
final class BackupCard extends StatefulWidget {
  const BackupCard({required this.controller, super.key});

  final AppController controller;

  @override
  State<BackupCard> createState() => _BackupCardState();
}

final class _BackupCardState extends State<BackupCard> {
  bool _working = false;

  LocalBackupService get _backup => widget.controller.backup;

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) {
      return;
    }
    setState(() => _working = true);
    try {
      await action();
    } on VaultAuthException catch (error) {
      _show(error.message);
    } on BackupMismatchException catch (error) {
      _show(error.message);
    } on FormatException catch (error) {
      _show('备份文件无法使用：${error.message}');
    } on Object catch (error) {
      _show('$error');
    } finally {
      if (mounted) {
        setState(() => _working = false);
      }
    }
  }

  Future<void> _enable() => _run(() async {
        final String? password = await askPassword(
          context,
          title: '开启本地加密备份',
          message: '备份用登录密码加密。重装 MYChat 后，用同一个密码即可恢复。',
          confirmLabel: '开启',
        );
        if (password == null) {
          return;
        }
        if (!await _backup.enableWithPassword(password)) {
          _show('登录密码不正确');
          return;
        }
        _show('已开启，正在生成第一份备份');
      });

  Future<void> _backupNow() => _run(() async {
        final BackupSummary summary = await _backup.backupNow();
        _show('已备份${summary.describe()}');
      });

  Future<void> _exportFull() => _run(() async {
        final String? location = await _backup.exportFull();
        if (location != null) {
          _show('完整备份已保存：$location');
        }
      });

  Future<void> _restore() => _run(() async {
        final BackupFile? file = await _backup.pickFile();
        if (file == null || !mounted) {
          return;
        }
        final BackupHeader header = await _backup.inspect(file);
        if (!mounted) {
          return;
        }
        final String? password = await askPassword(
          context,
          title: '从备份恢复',
          message: '${header.displayName}（${header.username}）的备份，'
              '生成于 ${formatBackupTime(header.createdAt)}。\n'
              '消息和设置会合并到当前账户；如果备份来自之前的安装，'
              '本机会切换回那台设备的密钥。',
          confirmLabel: '恢复',
        );
        if (password == null) {
          return;
        }
        final String note = await widget.controller.restoreBackup(file, password);
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (BuildContext context) => AlertDialog(
              title: const Text('恢复完成'),
              content: Text(note),
              actions: <Widget>[
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('好'),
                ),
              ],
            ),
          );
        }
      });

  String _status() {
    if (!_backup.attached) {
      return '正在准备本地存储…';
    }
    if (!_backup.enabled) {
      return '未开启。输入登录密码后，聊天记录、设置和设备密钥会加密备份到'
          '${_backup.automaticFolder}，重装应用后可以恢复。';
    }
    final DateTime? last = _backup.lastBackupAt;
    final BackupSummary? summary = _backup.lastSummary;
    final List<String> lines = <String>[
      if (last == null)
        _backup.autoSupported ? '已开启，第一份备份生成中' : '已开启。网页版不会自动写文件，可随时导出备份。'
      else
        '上次备份 ${formatBackupTime(last)}${summary == null ? '' : ' · ${summary.describe()}'}',
      if (_backup.lastLocation != null && _backup.autoSupported) _backup.lastLocation!,
    ];
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _backup,
        builder: (BuildContext context, Widget? child) {
          final ThemeData theme = Theme.of(context);
          final bool busy = _working || _backup.busy;
          return Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.enhanced_encryption_outlined),
                    title: const Text('本地加密备份'),
                    subtitle: Text(_status()),
                    isThreeLine: true,
                  ),
                  if (_backup.progress != null || busy)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const LinearProgressIndicator(),
                          if (_backup.progress != null) ...<Widget>[
                            const SizedBox(height: 6),
                            Text(_backup.progress!, style: theme.textTheme.bodySmall),
                          ],
                        ],
                      ),
                    ),
                  if (_backup.lastError != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        _backup.lastError!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        if (!_backup.enabled)
                          FilledButton.icon(
                            onPressed: busy || !_backup.attached ? null : _enable,
                            icon: const Icon(Icons.lock_outline),
                            label: const Text('输入密码开启'),
                          )
                        else ...<Widget>[
                          FilledButton.icon(
                            onPressed: busy ? null : _backupNow,
                            icon: const Icon(Icons.backup_outlined),
                            label: Text(_backup.autoSupported ? '立即备份' : '导出备份'),
                          ),
                          OutlinedButton.icon(
                            onPressed: busy ? null : _exportFull,
                            icon: const Icon(Icons.save_alt),
                            label: const Text('导出完整备份（含附件）'),
                          ),
                        ],
                        OutlinedButton.icon(
                          onPressed: busy || !_backup.attached ? null : _restore,
                          icon: const Icon(Icons.settings_backup_restore),
                          label: const Text('从备份恢复'),
                        ),
                      ],
                    ),
                  ),
                  if (_backup.enabled && _backup.autoSupported)
                    SwitchListTile(
                      value: _backup.autoBackup,
                      onChanged: busy
                          ? null
                          : (bool value) => unawaited(_backup.setAutoBackup(value)),
                      title: const Text('自动备份'),
                      subtitle: Text('有变化时写入 ${_backup.automaticFolder}'),
                    ),
                ],
              ),
            ),
          );
        },
      );
}
