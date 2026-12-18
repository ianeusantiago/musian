import 'package:material_ui/material_ui.dart';

enum MusianThemeId {
  labWhite,
  smoke;

  String get displayName => switch (this) {
        MusianThemeId.labWhite => 'Lab White',
        MusianThemeId.smoke => 'Smoke',
      };
}

@immutable
class MusianPalette extends ThemeExtension<MusianPalette> {
  const MusianPalette({
    required this.base,
    required this.panel,
    required this.content,
    required this.contentAlt,
    required this.gridLine,
    required this.text,
    required this.textMuted,
    required this.accent,
    required this.record,
    required this.phosphor,
    required this.glassTop,
    required this.glassBottom,
    required this.clipLilac,
    required this.clipIce,
    required this.clipPeach,
    required this.clipGreen,
    required this.stepOn,
    required this.stepOff,
    required this.pcbTrace,
    required this.pcbCopper,
    required this.trackStrip,
    required this.ledOn,
    required this.ledOff,
    required this.solo,
    required this.pcbSeed,
    required this.meterGreen,
    required this.meterYellow,
    required this.meterRed,
    required this.faderTrack,
    required this.faderCap,
  });

  final Color base, panel, content, contentAlt, gridLine, text, textMuted;
  final Color accent, record, phosphor, glassTop, glassBottom;
  final Color clipLilac, clipIce, clipPeach, clipGreen;
  final Color stepOn, stepOff, pcbTrace, pcbCopper;
  /// Track header color strips (one per colorIndex slot), mute LED on/off, solo LED.
  final List<Color> trackStrip;
  final Color ledOn, ledOff, solo;
  final int pcbSeed;
  /// Mixer: meter gradient (bottom→top) and fader track/cap.
  final Color meterGreen, meterYellow, meterRed, faderTrack, faderCap;

  static const _accent = Color(0xFF753BBD);
  static const _record = Color(0xFFF26A1B);
  static const _phosphor = Color(0xFFC9B6FF);
  static const _glassTop = Color.fromRGBO(105, 25, 215, .58);
  static const _glassBottom = Color.fromRGBO(52, 0, 125, .74);

  static const labWhite = MusianPalette(
    base: Color(0xFFF4F4F6),
    panel: Color(0xFFECEBF1),
    content: Color(0xFFFFFFFF),
    contentAlt: Color(0xFFF1EEF7),
    gridLine: Color(0xFFECEBF1),
    text: Color(0xFF222222),
    textMuted: Color(0xFF777777),
    accent: _accent,
    record: _record,
    phosphor: _phosphor,
    glassTop: _glassTop,
    glassBottom: _glassBottom,
    clipLilac: Color(0xFFEDE4FA),
    clipIce: Color(0xFFE1F1F8),
    clipPeach: Color(0xFFFCE9DC),
    clipGreen: Color(0xFFE7F5E9),
    stepOn: _accent,
    stepOff: Color(0xFFECEAF2),
    pcbTrace: Color(0x52783CD7),
    pcbCopper: Color(0x7A753BBD),
    trackStrip: [Color(0xFF8B5CC8), Color(0xFF3C9AC4), Color(0xFFE0702F), Color(0xFF4FA85C)],
    ledOn: Color(0xFF2FB863),
    ledOff: Color(0xFFC4C4CC),
    solo: Color(0xFFE59A00),
    pcbSeed: 1701,
    meterGreen: Color(0xFF2FB863),
    meterYellow: Color(0xFFE5C100),
    meterRed: Color(0xFFE0442F),
    faderTrack: Color(0xFFD6D4DE),
    faderCap: Color(0xFFFFFFFF),
  );

  static const smoke = MusianPalette(
    base: Color(0xFF16161C),
    panel: Color(0xFF2A2A30),
    content: Color(0xFF1C1C23),
    contentAlt: Color(0xFF2A2A33),
    gridLine: Color(0xFF24242B),
    text: Color(0xFFCFCBD8),
    textMuted: Color(0xFF8B8796),
    accent: _accent,
    record: _record,
    phosphor: _phosphor,
    glassTop: _glassTop,
    glassBottom: _glassBottom,
    clipLilac: Color(0x59753BBD),
    clipIce: Color(0x387FC8E8),
    clipPeach: Color(0x40F26A1B),
    clipGreen: Color(0x3378D28C),
    stepOn: _accent,
    stepOff: Color(0xFF2A2A33),
    pcbTrace: Color(0x26A06EF0),
    pcbCopper: Color(0x38C8AAFF),
    trackStrip: [Color(0xFFA27EE0), Color(0xFF5DB4DC), Color(0xFFF2813F), Color(0xFF6BC57A)],
    ledOn: Color(0xFF3DDC84),
    ledOff: Color(0xFF45424F),
    solo: Color(0xFFFFB020),
    pcbSeed: 4242,
    meterGreen: Color(0xFF3DDC84),
    meterYellow: Color(0xFFF2D43D),
    meterRed: Color(0xFFFF5A44),
    faderTrack: Color(0xFF3A3842),
    faderCap: Color(0xFFCFCBD8),
  );

  static MusianPalette of(MusianThemeId id) => switch (id) {
        MusianThemeId.labWhite => labWhite,
        MusianThemeId.smoke => smoke,
      };

  @override
  MusianPalette copyWith({Color? base, Color? panel}) => MusianPalette(
        base: base ?? this.base,
        panel: panel ?? this.panel,
        content: content,
        contentAlt: contentAlt,
        gridLine: gridLine,
        text: text,
        textMuted: textMuted,
        accent: accent,
        record: record,
        phosphor: phosphor,
        glassTop: glassTop,
        glassBottom: glassBottom,
        clipLilac: clipLilac,
        clipIce: clipIce,
        clipPeach: clipPeach,
        clipGreen: clipGreen,
        stepOn: stepOn,
        stepOff: stepOff,
        pcbTrace: pcbTrace,
        pcbCopper: pcbCopper,
        trackStrip: trackStrip,
        ledOn: ledOn,
        ledOff: ledOff,
        solo: solo,
        pcbSeed: pcbSeed,
        meterGreen: meterGreen,
        meterYellow: meterYellow,
        meterRed: meterRed,
        faderTrack: faderTrack,
        faderCap: faderCap,
      );

  @override
  MusianPalette lerp(ThemeExtension<MusianPalette>? other, double t) =>
      t < 0.5 || other is! MusianPalette ? this : other;
}
