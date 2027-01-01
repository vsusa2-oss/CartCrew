import 'package:material_ui/material_ui.dart';

import '../data/models.dart';

/// Shelf-label look: cool paper, leaf green for actions, and one yellow "tag" for the add button.
ThemeData cartTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF0B6B47), brightness: brightness).copyWith(
    primary: dark ? const Color(0xFF6FD6A6) : const Color(0xFF0B6B47),
    onPrimary: dark ? const Color(0xFF00301D) : Colors.white,
    surface: dark ? const Color(0xFF111714) : const Color(0xFFF3F6F4),
    surfaceContainerLowest: dark ? const Color(0xFF1A221E) : Colors.white,
    surfaceContainerHigh: dark ? const Color(0xFF242E29) : const Color(0xFFE6ECE8),
    onSurface: dark ? const Color(0xFFE8EFEA) : const Color(0xFF14211B),
    onSurfaceVariant: dark ? const Color(0xFFA9B8B0) : const Color(0xFF52625A),
    outlineVariant: dark ? const Color(0xFF34413A) : const Color(0xFFD3DCD6),
    tertiaryContainer: const Color(0xFFFFCB3D),
    onTertiaryContainer: const Color(0xFF2B2000),
  );
  final base = ThemeData(colorScheme: scheme, fontFamily: 'Figtree');
  TextStyle? display(TextStyle? s, double size) =>
      s?.copyWith(fontFamily: 'Bricolage', fontSize: size, fontVariations: const [FontVariation('wght', 700)], letterSpacing: -0.4, height: 1.15);
  final text = base.textTheme.copyWith(
    headlineMedium: display(base.textTheme.headlineMedium, 30),
    headlineSmall: display(base.textTheme.headlineSmall, 24),
    titleLarge: display(base.textTheme.titleLarge, 21),
    titleMedium: base.textTheme.titleMedium?.copyWith(fontVariations: const [FontVariation('wght', 650)], fontSize: 16.5),
    labelLarge: base.textTheme.labelLarge?.copyWith(fontVariations: const [FontVariation('wght', 600)]),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarThemeData(backgroundColor: scheme.surface, scrolledUnderElevation: 0, centerTitle: false, titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface)),
    cardTheme: CardThemeData(
      elevation: 0, margin: EdgeInsets.zero, color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: scheme.outlineVariant)),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(48, 48), shape: shape)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), shape: shape)),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(minimumSize: const Size(48, 48), shape: shape)),
    floatingActionButtonTheme: FloatingActionButtonThemeData(backgroundColor: scheme.tertiaryContainer, foregroundColor: scheme.onTertiaryContainer, elevation: 2),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true, fillColor: scheme.surfaceContainerLowest,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: scheme.outlineVariant)),
    ),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: scheme.surface, showDragHandle: true),
    navigationBarTheme: NavigationBarThemeData(backgroundColor: scheme.surfaceContainerLowest, height: 68),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// Status is always shown as icon + word + colour, never colour alone.
({IconData icon, Color color}) statusLook(BuildContext context, ItemStatus s) {
  final dark = Theme.brightnessOf(context) == Brightness.dark;
  return switch (s) {
    ItemStatus.toBuy => (icon: Icons.shopping_basket_outlined, color: dark ? const Color(0xFF9DBDFF) : const Color(0xFF2456B8)),
    ItemStatus.bought => (icon: Icons.check_circle_outline, color: dark ? const Color(0xFF6FD6A6) : const Color(0xFF0B6B47)),
    ItemStatus.notAvailable => (icon: Icons.remove_shopping_cart_outlined, color: dark ? const Color(0xFFFFB57A) : const Color(0xFFA34A00)),
    ItemStatus.noLongerNeeded => (icon: Icons.do_not_disturb_on_outlined, color: Theme.of(context).colorScheme.onSurfaceVariant),
  };
}

const _badgeColors = [Color(0xFF1F5FBF), Color(0xFFB3261E), Color(0xFF0B6B47), Color(0xFF7A3E9D), Color(0xFF9A5200), Color(0xFF00677D), Color(0xFFA0285F), Color(0xFF4E5B00)];
Color colorFor(String key) => _badgeColors[key.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0x7fffffff) % _badgeColors.length];
