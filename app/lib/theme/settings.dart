import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'musian_palette.dart';

const kMaxRecentProjects = 5;

class MusianSettings {
  const MusianSettings({
    this.themeId = MusianThemeId.labWhite,
    this.glassIntensity = 1.0,
    this.stretchSamplesToBpm = true,
    this.recentProjects = const [],
    this.latencyCompMs = 0,
  });

  /// Manual recording latency compensation, -200..200 ms (added to the
  /// measured input + output latency).
  final int latencyCompMs;

  final MusianThemeId themeId;
  final double glassIntensity;
  final bool stretchSamplesToBpm;

  /// Recently saved/opened `.musian` files, newest first (max [kMaxRecentProjects]).
  final List<String> recentProjects;

  MusianSettings copyWith({
    MusianThemeId? themeId,
    double? glassIntensity,
    bool? stretchSamplesToBpm,
    List<String>? recentProjects,
    int? latencyCompMs,
  }) =>
      MusianSettings(
        themeId: themeId ?? this.themeId,
        glassIntensity: glassIntensity ?? this.glassIntensity,
        stretchSamplesToBpm: stretchSamplesToBpm ?? this.stretchSamplesToBpm,
        recentProjects: recentProjects ?? this.recentProjects,
        latencyCompMs: latencyCompMs ?? this.latencyCompMs,
      );
}

class SettingsNotifier extends Notifier<MusianSettings> {
  @override
  MusianSettings build() => const MusianSettings();

  void setTheme(MusianThemeId id) => state = state.copyWith(themeId: id);

  void setGlassIntensity(double v) =>
      state = state.copyWith(glassIntensity: v.clamp(0.0, 1.0).toDouble());

  void setStretchSamplesToBpm(bool v) => state = state.copyWith(stretchSamplesToBpm: v);

  void setLatencyCompMs(int ms) => state = state.copyWith(latencyCompMs: ms.clamp(-200, 200));

  /// Moves [path] to the front of the recent list (case-insensitive on Windows paths).
  void addRecentProject(String path) {
    final key = path.toLowerCase();
    state = state.copyWith(recentProjects: [
      path,
      ...state.recentProjects.where((p) => p.toLowerCase() != key),
    ].take(kMaxRecentProjects).toList(growable: false));
  }
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, MusianSettings>(SettingsNotifier.new);
