import 'package:material_ui/material_ui.dart';

import 'musian_palette.dart';
export 'musian_palette.dart';

/// Nitrous design tokens: cold-white "lab" base, black text, translucent
/// purple only on live things (playhead, selection, active state).
abstract final class Nitrous {
  static const background = Color(0xFFF7F8FA);
  static const surface = Color(0xFFFFFFFF);
  static const panel = Color(0xFFEEF0F3);
  static const line = Color(0xFFE1E4E9);
  static const ink = Color(0xFF0E0F12);
  static const inkMuted = Color(0xFF6B7079);
  static const live = Color(0xFF6B2BD9);
  static Color get liveGlow => live.withValues(alpha: 0.35);

  /// Desaturated pastel track colours (GarageBand-like, on white).
  static const trackColors = <Color>[
    Color(0xFFB9D4EA), // blue
    Color(0xFFC8E3C5), // green
    Color(0xFFF1D9B5), // sand
    Color(0xFFE9C3CC), // rose
    Color(0xFFD6CCEB), // lilac
    Color(0xFFBFE2DF), // teal
  ];

  static Color trackColor(int index) => trackColors[index % trackColors.length];

  static const mono = TextStyle(
    fontFamily: 'JetBrainsMono',
    fontFamilyFallback: ['monospace'],
    fontFeatures: [FontFeature.tabularFigures()],
    color: ink,
    letterSpacing: 1.2,
  );
}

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
