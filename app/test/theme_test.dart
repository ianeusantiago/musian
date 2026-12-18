import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/theme/settings.dart';

void main() {
  test('display names', () {
    expect(MusianThemeId.labWhite.displayName, 'Lab White');
    expect(MusianThemeId.smoke.displayName, 'Smoke');
  });

  test('palette values', () {
    final lab = MusianPalette.of(MusianThemeId.labWhite);
    final smoke = MusianPalette.of(MusianThemeId.smoke);
    expect(lab.base, const Color(0xFFF4F4F6));
    expect(smoke.base, const Color(0xFF16161C));
    expect(smoke.panel, const Color(0xFF2A2A30));
    for (final p in [lab, smoke]) {
      expect(p.accent, const Color(0xFF753BBD));
      expect(p.record, const Color(0xFFF26A1B));
      expect(p.phosphor, const Color(0xFFC9B6FF));
    }
    expect(lab.pcbSeed, isNot(smoke.pcbSeed));
  });

  test('musianTheme carries palette extension', () {
    final t = musianTheme(MusianThemeId.smoke);
    expect(t.extension<MusianPalette>()!.base, const Color(0xFF16161C));
  });

  test('desktop fonts, no ripples, compact menus', () {
    for (final id in MusianThemeId.values) {
      final t = musianTheme(id);
      expect(t.textTheme.bodyMedium!.fontFamily, 'Segoe UI Variable');
      expect(t.splashFactory, NoSplash.splashFactory);
      expect(t.menuButtonTheme.style!.minimumSize!.resolve({}), const Size(200, 24));
    }
    expect(musianMono.fontFamily, 'JetBrainsMono');
  });

  test('settings defaults and clamping', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    var s = c.read(settingsProvider);
    expect(s.themeId, MusianThemeId.labWhite);
    expect(s.glassIntensity, 1.0);
    expect(s.stretchSamplesToBpm, true);
    c.read(settingsProvider.notifier).setGlassIntensity(1.7);
    expect(c.read(settingsProvider).glassIntensity, 1.0);
    c.read(settingsProvider.notifier).setGlassIntensity(-1);
    expect(c.read(settingsProvider).glassIntensity, 0.0);
    c.read(settingsProvider.notifier).setTheme(MusianThemeId.smoke);
    expect(c.read(settingsProvider).themeId, MusianThemeId.smoke);
  });
}
