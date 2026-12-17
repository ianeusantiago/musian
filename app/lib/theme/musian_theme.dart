import 'package:material_ui/material_ui.dart';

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
    fontFamily: 'monospace',
    fontFamilyFallback: ['RobotoMono', 'Courier'],
    fontFeatures: [FontFeature.tabularFigures()],
    color: ink,
    letterSpacing: 1.2,
  );
}

ThemeData musianTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Nitrous.live,
    brightness: Brightness.light,
  ).copyWith(
    primary: Nitrous.live,
    surface: Nitrous.surface,
    onSurface: Nitrous.ink,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Nitrous.background,
    dividerColor: Nitrous.line,
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Nitrous.ink,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Nitrous.ink,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
      ),
    ),
  );
}
