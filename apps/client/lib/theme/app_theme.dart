import 'package:flutter/material.dart';

/// Visual language: calm neutral surfaces, one green accent, rounded cards,
/// WeChat-like chat colours. Every screen reads colours from here.
abstract final class AppTheme {
  static const Color brand = Color(0xFF07C160);
  static const Color brandDark = Color(0xFF06AD56);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final bool dark = brightness == Brightness.dark;
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: brand,
      brightness: brightness,
    ).copyWith(
      primary: dark ? const Color(0xFF2BD57B) : brandDark,
      onPrimary: Colors.white,
      surface: dark ? const Color(0xFF181818) : Colors.white,
      surfaceContainerLowest: dark ? const Color(0xFF111111) : const Color(0xFFF7F7F7),
      surfaceContainerLow: dark ? const Color(0xFF1E1E1E) : const Color(0xFFF2F2F2),
      surfaceContainer: dark ? const Color(0xFF232323) : const Color(0xFFEDEDED),
      surfaceContainerHigh: dark ? const Color(0xFF2A2A2A) : const Color(0xFFE6E6E6),
    );
    final BorderRadius radius = BorderRadius.circular(14);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surfaceContainerLow,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: dark ? const Color(0xFF202020) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        margin: EdgeInsets.zero,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
        thickness: 0.6,
        space: 0.6,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF262626) : const Color(0xFFF4F4F4),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: scheme.primary, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(borderRadius: radius),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 44),
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        iconColor: scheme.onSurfaceVariant,
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 64,
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary.withValues(alpha: 0.14),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w400,
            color: states.contains(WidgetState.selected) ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide.none,
      ),
      extensions: <ThemeExtension<dynamic>>[ChatColors.of(dark)],
    );
  }
}

/// Chat-specific colours (bubbles and the chat background).
@immutable
final class ChatColors extends ThemeExtension<ChatColors> {
  const ChatColors({
    required this.background,
    required this.mine,
    required this.onMine,
    required this.theirs,
    required this.onTheirs,
    required this.meta,
    required this.cipher,
  });

  factory ChatColors.of(bool dark) => dark
      ? const ChatColors(
          background: Color(0xFF111111),
          mine: Color(0xFF3EB575),
          onMine: Color(0xFF0B1A10),
          theirs: Color(0xFF2C2C2C),
          onTheirs: Color(0xFFE8E8E8),
          meta: Color(0xFF8A8A8A),
          cipher: Color(0xFF3A3324),
        )
      : const ChatColors(
          background: Color(0xFFEDEDED),
          mine: Color(0xFF95EC69),
          onMine: Color(0xFF111111),
          theirs: Colors.white,
          onTheirs: Color(0xFF111111),
          meta: Color(0xFF8C8C8C),
          cipher: Color(0xFFFFF4D6),
        );

  final Color background;
  final Color mine;
  final Color onMine;
  final Color theirs;
  final Color onTheirs;
  final Color meta;
  final Color cipher;

  static ChatColors resolve(BuildContext context) =>
      Theme.of(context).extension<ChatColors>() ??
      ChatColors.of(Theme.of(context).brightness == Brightness.dark);

  @override
  ChatColors copyWith({
    Color? background,
    Color? mine,
    Color? onMine,
    Color? theirs,
    Color? onTheirs,
    Color? meta,
    Color? cipher,
  }) =>
      ChatColors(
        background: background ?? this.background,
        mine: mine ?? this.mine,
        onMine: onMine ?? this.onMine,
        theirs: theirs ?? this.theirs,
        onTheirs: onTheirs ?? this.onTheirs,
        meta: meta ?? this.meta,
        cipher: cipher ?? this.cipher,
      );

  @override
  ChatColors lerp(ThemeExtension<ChatColors>? other, double t) {
    if (other is! ChatColors) {
      return this;
    }
    return ChatColors(
      background: Color.lerp(background, other.background, t)!,
      mine: Color.lerp(mine, other.mine, t)!,
      onMine: Color.lerp(onMine, other.onMine, t)!,
      theirs: Color.lerp(theirs, other.theirs, t)!,
      onTheirs: Color.lerp(onTheirs, other.onTheirs, t)!,
      meta: Color.lerp(meta, other.meta, t)!,
      cipher: Color.lerp(cipher, other.cipher, t)!,
    );
  }
}
