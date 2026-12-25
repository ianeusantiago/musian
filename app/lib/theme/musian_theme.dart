import 'package:material_ui/material_ui.dart';

import 'musian_palette.dart';
export 'musian_palette.dart';

/// JetBrains Mono for numbers (BPM, time, steps); UI text uses Segoe UI.
const musianMono = TextStyle(
  fontFamily: 'JetBrainsMono',
  fontFeatures: [FontFeature.tabularFigures()],
);

ThemeData musianTheme(MusianThemeId id) {
  final p = MusianPalette.of(id);
  final dark = id == MusianThemeId.smoke;
  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: dark ? Brightness.dark : Brightness.light,
  ).copyWith(primary: p.accent, surface: p.content, onSurface: p.text);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.base,
    dividerColor: p.gridLine,
    fontFamily: 'Segoe UI Variable',
    fontFamilyFallback: const ['Segoe UI'],
    extensions: [p],
    // Desktop feel: no ripples, compact controls, FL-style menus.
    splashFactory: NoSplash.splashFactory,
    visualDensity: VisualDensity.compact,
    hoverColor: Colors.transparent,
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(p.content),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(10),
        shadowColor: const WidgetStatePropertyAll(Color(0x66140032)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 3)),
        visualDensity: VisualDensity.compact,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(color: p.gridLine),
          ),
        ),
      ),
    ),
    menuButtonTheme: MenuButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(200, 24)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
        textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 12, fontFamily: 'Segoe UI Variable', fontFamilyFallback: ['Segoe UI'])),
        visualDensity: VisualDensity.compact,
        splashFactory: NoSplash.splashFactory,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? p.textMuted
              : (s.contains(WidgetState.hovered) || s.contains(WidgetState.focused))
              ? Colors.white
              : p.text,
        ),
        iconColor: WidgetStateProperty.resolveWith(
          (s) => (s.contains(WidgetState.hovered) || s.contains(WidgetState.focused))
              ? Colors.white
              : p.text,
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => (s.contains(WidgetState.hovered) || s.contains(WidgetState.focused)) &&
                  !s.contains(WidgetState.disabled)
              ? p.accent
              : Colors.transparent,
        ),
      ),
    ),
  );
}
