import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/avatar_repository.dart';

final class UserAvatar extends StatefulWidget {
  const UserAvatar({
    required this.repository,
    required this.userId,
    required this.avatarVersion,
    required this.displayName,
    this.radius = 22,
    super.key,
  });

  final AvatarRepository repository;
  final String userId;
  final int? avatarVersion;
  final String displayName;
  final double radius;

  @override
  State<UserAvatar> createState() => _UserAvatarState();
}

final class _UserAvatarState extends State<UserAvatar> {
  late Future<Uint8List?> _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(UserAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.avatarVersion != widget.avatarVersion ||
        oldWidget.repository != widget.repository) {
      _load();
    }
  }

  void _load() {
    _image = widget.repository.getAvatar(
      userId: widget.userId,
      avatarVersion: widget.avatarVersion,
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: _image,
        builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
          final Uint8List? bytes = snapshot.data;
          return CircleAvatar(
            radius: widget.radius,
            child: bytes == null
                ? Text(_initial(widget.displayName))
                : ClipOval(
                    child: Image.memory(
                      bytes,
                      width: widget.radius * 2,
                      height: widget.radius * 2,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (
                        BuildContext context,
                        Object error,
                        StackTrace? stackTrace,
                      ) => Center(child: Text(_initial(widget.displayName))),
                    ),
                  ),
          );
        },
      );

  static String _initial(String value) {
    final String trimmed = value.trim();
    return trimmed.isEmpty ? '?' : String.fromCharCode(trimmed.runes.first);
  }
}
