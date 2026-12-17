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
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.panel,
      contentTextStyle: TextStyle(color: p.text),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.accent,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
      ),
    ),
  );
}
