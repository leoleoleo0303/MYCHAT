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
          final double size = widget.radius * 2;
          final Widget fallback = InitialAvatar(
            seed: widget.userId,
            label: widget.displayName,
            size: size,
          );
          return ClipRRect(
            borderRadius: BorderRadius.circular(size * 0.28),
            child: bytes == null
                ? fallback
                : Image.memory(
                    bytes,
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (
                      BuildContext context,
                      Object error,
                      StackTrace? stackTrace,
                    ) =>
                        fallback,
                  ),
          );
        },
      );
}

/// Rounded-square avatar with the first character of [label] on a colour
/// picked deterministically from [seed], so one person always gets one colour.
final class InitialAvatar extends StatelessWidget {
  const InitialAvatar({
    required this.seed,
    required this.label,
    this.size = 44,
    this.icon,
    this.color,
    super.key,
  });

  final String seed;
  final String label;
  final double size;
  final IconData? icon;
  final Color? color;

  static const List<Color> palette = <Color>[
    Color(0xFF4F86F7),
    Color(0xFF07C160),
    Color(0xFFFA9D3B),
    Color(0xFFE5586E),
    Color(0xFF8E6CEF),
    Color(0xFF16B3C8),
    Color(0xFF5C6BC0),
    Color(0xFFD4A017),
  ];

  static Color colorFor(String seed) {
    int hash = 0;
    for (final int unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return palette[hash % palette.length];
  }

  static String initialOf(String value) {
    final String trimmed = value.trim();
    return trimmed.isEmpty
        ? '?'
        : String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color ?? colorFor(seed),
          borderRadius: BorderRadius.circular(size * 0.28),
        ),
        alignment: Alignment.center,
        child: icon != null
            ? Icon(icon, color: Colors.white, size: size * 0.55)
            : Text(
                initialOf(label),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: size * 0.42,
                  fontWeight: FontWeight.w600,
                  height: 1,
                ),
              ),
      );
}
