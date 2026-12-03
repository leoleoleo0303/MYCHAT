import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config/app_config.dart';
import '../models/ai_models.dart';
import '../models/auth_models.dart';
import '../models/friend_models.dart';
import '../models/user_models.dart';
import '../state/app_controller.dart';
import '../widgets/backup_widgets.dart';
import '../widgets/cipher_widgets.dart';
import '../widgets/common_widgets.dart';
import '../widgets/user_avatar.dart';
import 'ai_settings_screen.dart';

final class ProfileScreen extends StatefulWidget {
  const ProfileScreen({required this.controller, super.key});

  final AppController controller;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

final class _ProfileScreenState extends State<ProfileScreen> {
  List<OwnDevice> _devices = const <OwnDevice>[];
  bool _loading = true;
  bool _acting = false;
  bool _avatarBusy = false;
  bool _inviteBusy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<OwnDevice> value =
          await widget.controller.api.getOwnDevices();
      if (!mounted) {
        return;
      }
      setState(() {
        _devices = value;
        _loading = false;
      });
    } on Object catch (exception) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = exception.toString();
        });
      }
    }
  }

  Future<void> _pickAvatar() async {
    if (_avatarBusy) {
      return;
    }
    final FilePickerResult? result = await FilePicker.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: true,
    );
    if (result == null || !mounted) {
      return;
    }
    final Uint8List? bytes = result.files.single.bytes;
    if (bytes == null) {
      setState(() => _error = '无法在内存中读取头像图片');
      return;
    }
    if (bytes.length > AppConfig.maxAvatarBytes) {
      setState(
        () => _error = '头像不能超过 ${fileSizeLabel(AppConfig.maxAvatarBytes)}',
      );
      return;
    }
    setState(() {
      _avatarBusy = true;
      _error = null;
    });
    try {
      await widget.controller.uploadAvatar(bytes);
      if (!mounted) {
        return;
      }
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('头像已更新')),
      );
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _avatarBusy = false);
      }
    }
  }

  Future<void> _deleteAvatar() async {
    if (_avatarBusy || widget.controller.session?.user.avatarVersion == null) {
      return;
    }
    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: const Text('删除头像'),
            content: const Text('将恢复为名称首字头像。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _avatarBusy = true;
      _error = null;
    });
    try {
      await widget.controller.deleteAvatar();
      if (mounted) {
        setState(() {});
      }
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _avatarBusy = false);
      }
    }
  }

  Future<void> _showFriendInvite() async {
    if (_inviteBusy) {
      return;
    }
    setState(() {
      _inviteBusy = true;
      _error = null;
    });
    try {
      final CreatedFriendInvite invite =
          await widget.controller.api.createFriendInvite();
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: const Text('我的好友二维码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: QrImageView(
                  data: invite.qrPayload,
                  version: QrVersions.auto,
                  size: 220,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '这是短期单次邀请。对方扫码确认后会直接成为好友，请只展示给你信任的人。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text('有效期至 ${compactDateTime(invite.expiresAt)}'),
            ],
          ),
          actions: <Widget>[
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: invite.qrPayload));
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text('邀请链接已复制，仅可使用一次，请只发给信任的人'),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.copy),
              label: const Text('复制邀请链接'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('完成'),
            ),
          ],
        ),
      );
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _inviteBusy = false);
      }
    }
  }

  Future<void> _revoke(OwnDevice device) async {
    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: const Text('撤销设备'),
            content: Text('撤销“${device.name}”后，该设备需使用新密钥重新登录。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('撤销'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await widget.controller.api.revokeDevice(device.id);
      if (!mounted) {
        return;
      }
      await _load();
    } on Object catch (exception) {
      if (mounted) {
        setState(() => _error = exception.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SessionData? session = widget.controller.session;
    if (session == null) {
      return const EmptyView(icon: Icons.logout, message: '会话已结束');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: <Widget>[
                  Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      UserAvatar(
                        repository: widget.controller.avatars,
                        userId: session.user.id,
                        avatarVersion: session.user.avatarVersion,
                        displayName: session.user.displayName,
                        radius: 34,
                      ),
                      Positioned(
                        right: -8,
                        bottom: -8,
                        child: IconButton.filled(
                          tooltip: '更换头像',
                          iconSize: 16,
                          visualDensity: VisualDensity.compact,
                          onPressed: _avatarBusy ? null : _pickAvatar,
                          icon: const Icon(Icons.photo_camera_outlined),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          session.user.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '账号：${session.user.username}',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        if (session.user.avatarVersion != null)
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 30),
                            ),
                            onPressed: _avatarBusy ? null : _deleteAvatar,
                            child: const Text('删除头像'),
                          ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    tooltip: '我的好友二维码',
                    onPressed: _inviteBusy ? null : _showFriendInvite,
                    icon: _inviteBusy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.qr_code_2),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.key_outlined),
              title: const Text('解码工具'),
              subtitle: const Text('Base64、Hex、ROT13、摩斯码、倒序、口令解密'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showDecodeTool(context),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: Icon(
                widget.controller.pushAvailable
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_off_outlined,
              ),
              title: const Text('消息推送'),
              subtitle: Text(_pushStatus()),
            ),
          ),
          Card(
            child: ListenableBuilder(
              listenable: widget.controller.ai,
              builder: (BuildContext context, Widget? child) {
                final AiSettings ai = widget.controller.ai.settings;
                return ListTile(
                  leading: const Icon(Icons.smart_toy_outlined),
                  title: const Text('AI 助手'),
                  subtitle: Text(
                    !ai.enabled
                        ? '未启用 · 自动回复、审核发送、意图说明、AI 生图、素材库'
                        : ai.paused
                            ? '已全部暂停'
                            : '已启用 · ${AiProviderPreset.byId(ai.providerId).label} · ${ai.chatModel}',
                  ),
                  trailing: ai.enabled
                      ? TextButton(
                          onPressed: () => widget.controller.ai.setPaused(!ai.paused),
                          child: Text(ai.paused ? '恢复' : '全部暂停'),
                        )
                      : const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          AiSettingsScreen(controller: widget.controller),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          BackupCard(controller: widget.controller),
          const SizedBox(height: 18),
          Text('设备', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_devices.isEmpty)
            const ListTile(title: Text('没有设备记录'))
          else
            ..._devices.map(
              (OwnDevice device) => Card(
                child: ListTile(
                  leading: Icon(
                    device.platform == 'WEB'
                        ? Icons.language
                        : Icons.smartphone,
                  ),
                  title: Text(
                    '${device.name}${device.current ? '（当前）' : ''}',
                  ),
                  subtitle: Text(
                    device.revokedAt != null
                        ? '已撤销 · ${compactDateTime(device.revokedAt!)}'
                        : '最近活动：${device.lastSeenAt == null ? '未知' : compactDateTime(device.lastSeenAt!)}',
                  ),
                  trailing: !device.current && device.revokedAt == null
                      ? IconButton(
                          tooltip: '撤销设备',
                          onPressed: _acting ? null : () => _revoke(device),
                          icon: const Icon(Icons.phonelink_erase),
                        )
                      : null,
                ),
              ),
            ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: widget.controller.busy ? null : widget.controller.logout,
            icon: const Icon(Icons.logout),
            label: const Text('退出登录'),
          ),
          const SizedBox(height: 12),
          Text(
            '退出会注销当前推送和令牌；设备私钥仍安全保留，以便再次作为同一设备登录。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  String _pushStatus() {
    if (!widget.controller.pushConfigured) {
      return '未配置 Firebase，聊天功能不受影响';
    }
    if (!widget.controller.pushAvailable) {
      return 'Firebase 初始化失败或当前平台不可用';
    }
    return widget.controller.pushInitialized
        ? '已初始化；系统权限和服务端 FCM 配置决定实际投递'
        : '登录后自动初始化并申请系统通知权限';
  }
}
