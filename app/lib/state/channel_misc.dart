import 'sampler_settings.dart';

/// Channel Misc param ids (musian_channel_misc_param, plan 18 task-1 report).
/// Same ids for sampler and synth channels; [kMiscSamplerOnly] are refused
/// by synth channels.
abstract final class MiP {
  static const levelPan = 0, levelVol = 1, levelModX = 2, levelModY = 3;
  static const gate = 4, shift = 5, swing = 6;
  static const arpDir = 7, arpSpeed = 8, arpGate = 9, arpRange = 10, arpChord = 11, arpRepeat = 12;
  static const echoCount = 13, echoTime = 14, echoFeedback = 15, echoPan = 16, echoPingPong = 17;
  static const echoModX = 18, echoPitch = 19;
  static const keyVol = 20, keyPan = 21, keyModX = 22, keyModY = 23;
  static const velVol = 24, velPan = 25, velModX = 26, velModY = 27;
}

/// Params synth channels do not have (Mod X / Mod Y).
const kMiscSamplerOnly = {MiP.levelModX, MiP.levelModY, MiP.echoModX, MiP.keyModX, MiP.keyModY, MiP.velModX, MiP.velModY};

/// Echo time a "Fat" toggle-off returns to (the default).
const kEchoDefaultTime = 3.0;

const kMiscParams = <SamplerParamSpec>[
  SamplerParamSpec('levelPan', 'Pan', -1, 1, 0),
  SamplerParamSpec('levelVol', 'Volume', 0, 2, 1),
  SamplerParamSpec('levelModX', 'Mod X', -1, 1, 0),
  SamplerParamSpec('levelModY', 'Mod Y', -1, 1, 0),
  SamplerParamSpec('gate', 'Gate', 0, 1, 0),
  SamplerParamSpec('shift', 'Shift', 0, 1, 0),
  SamplerParamSpec('swing', 'Swing', 0, 1, 0),
  SamplerParamSpec('arpDir', 'Direção', 0, 5, 0, whole: true),
  SamplerParamSpec('arpSpeed', 'Velocidade', 0.25, 16, 1),
  SamplerParamSpec('arpGate', 'Gate arp', 0, 1, 1),
  SamplerParamSpec('arpRange', 'Oitavas', 1, 4, 1, whole: true),
  SamplerParamSpec('arpChord', 'Acorde', 0, 8, 0, whole: true),
  SamplerParamSpec('arpRepeat', 'Repetir', 1, 8, 1, whole: true),
  SamplerParamSpec('echoCount', 'Ecos', 0, 10, 0, whole: true),
  SamplerParamSpec('echoTime', 'Tempo', 0, 16, 3),
  SamplerParamSpec('echoFeedback', 'Feedback', 0, 1, 0.5),
  SamplerParamSpec('echoPan', 'Pan eco', -1, 1, 0),
  SamplerParamSpec('echoPingPong', 'Ping-pong', 0, 1, 0, whole: true),
  SamplerParamSpec('echoModX', 'Mod X eco', -1, 1, 0),
  SamplerParamSpec('echoPitch', 'Pitch eco', -12, 12, 0, whole: true),
  SamplerParamSpec('keyVol', 'Key → Vol', -1, 1, 0),
  SamplerParamSpec('keyPan', 'Key → Pan', -1, 1, 0),
  SamplerParamSpec('keyModX', 'Key → Mod X', -1, 1, 0),
  SamplerParamSpec('keyModY', 'Key → Mod Y', -1, 1, 0),
  SamplerParamSpec('velVol', 'Vel → Vol', -1, 1, 1),
  SamplerParamSpec('velPan', 'Vel → Pan', -1, 1, 0),
  SamplerParamSpec('velModX', 'Vel → Mod X', -1, 1, 0),
  SamplerParamSpec('velModY', 'Vel → Mod Y', -1, 1, 0),
];

/// Defaults per param (same as `kMiscParams[i].defaultValue`).
const kMiscDefaults = <double>[0, 1, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 1, 0, 3, 0.5, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0];

const kArpDirections = ['Off', 'Up', 'Down', 'Up-down', 'Down-up', 'Random'];
const kArpChords = ['Nenhum', 'Maior', 'Menor', 'Sus4', '7', 'm7', 'maj7', 'Dim', 'Aum'];

/// Shown when the engine ran out of NoteFx slots (the channel plays dry).
const kNoteFxFullHint = 'Limite de canais com arpejador/eco atingido';

/// Optional `.musian` `misc:{…}` block: the non-default params only.
Map<String, double> miscParamsToJson(List<double> ps) => {
      for (var i = 0; i < kMiscParams.length && i < ps.length; i++)
        if (ps[i] != kMiscParams[i].defaultValue) kMiscParams[i].key: ps[i],
    };

/// Params from a `misc:{…}` block: missing / unknown / non-finite → default,
/// out of range → clamped.
List<double> normalisedMiscParams(Map<String, Object?> m) => List.unmodifiable([
      for (final p in kMiscParams)
        switch (m[p.key]) {
          final num v when v.isFinite => p.clamp(v.toDouble()),
          _ => p.defaultValue,
        },
    ]);

/// Steps → note length ("1/16" = 1 step, "1 bar" = 16).
String _steps(double v) {
  if (v >= 16) return '1 bar';
  final d = 16 / v;
  if ((d - d.roundToDouble()).abs() < 1e-6) return '1/${d.round()}';
  return '${v.toStringAsFixed(2)} st';
}

String formatMiscParam(int n, double v) {
  switch (n) {
    case MiP.levelVol:
      return '${(v * 100).round()} %';
    case MiP.arpDir:
      return kArpDirections[v.round().clamp(0, 5)];
    case MiP.arpChord:
      return kArpChords[v.round().clamp(0, 8)];
    case MiP.arpSpeed:
      return _steps(v);
    case MiP.echoTime:
      return v == 0 ? 'Fat' : _steps(v);
    case MiP.arpRange:
      return '${v.round()} oit';
    case MiP.arpRepeat || MiP.echoCount:
      return '${v.round()}';
    case MiP.echoPingPong:
      return v >= 0.5 ? 'On' : 'Off';
    case MiP.echoPitch:
      return '${v > 0 ? '+' : ''}${v.round()} st';
    default:
      return '${(v * 100).round()} %';
  }
}
