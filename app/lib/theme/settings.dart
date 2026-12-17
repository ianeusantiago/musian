import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'musian_palette.dart';

class MusianSettings {
  const MusianSettings({
    this.themeId = MusianThemeId.labWhite,
    this.glassIntensity = 1.0,
    this.stretchSamplesToBpm = true,
  });

  final MusianThemeId themeId;
  final double glassIntensity;
  final bool stretchSamplesToBpm;

  MusianSettings copyWith({
    MusianThemeId? themeId,
    double? glassIntensity,
    bool? stretchSamplesToBpm,
  }) =>
      MusianSettings(
        themeId: themeId ?? this.themeId,
        glassIntensity: glassIntensity ?? this.glassIntensity,
        stretchSamplesToBpm: stretchSamplesToBpm ?? this.stretchSamplesToBpm,
      );
}

class SettingsNotifier extends Notifier<MusianSettings> {
  @override
  MusianSettings build() => const MusianSettings();

  void setTheme(MusianThemeId id) => state = state.copyWith(themeId: id);

  void setGlassIntensity(double v) =>
      state = state.copyWith(glassIntensity: v.clamp(0.0, 1.0).toDouble());

  void setStretchSamplesToBpm(bool v) => state = state.copyWith(stretchSamplesToBpm: v);
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, MusianSettings>(SettingsNotifier.new);
