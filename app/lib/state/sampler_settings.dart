import 'package:flutter/foundation.dart';

/// One sampler channel setting, in engine units (musian_channel_sampler_param).
@immutable
class SamplerParamSpec {
  const SamplerParamSpec(this.key, this.name, this.min, this.max, this.defaultValue,
      {this.whole = false});

  /// JSON key in the `.musian` `sampler:{…}` block.
  final String key;
  final String name;
  final double min, max, defaultValue;

  /// Bools and ints: the engine refuses fractions.
  final bool whole;

  double clamp(double v) {
    final x = v.clamp(min, max).toDouble();
    return whole ? x.roundToDouble() : x;
  }
}

/// Param ids (engine order, see task-1 report).
abstract final class SmP {
  static const startOffset = 0, loopOn = 1, loopStart = 2, loopEnd = 3, pingPong = 4;
  static const declick = 5, reverse = 6, rootNote = 7, fineCents = 8, pitchCents = 9;
  static const maxVoices = 10, mono = 11, porta = 12, slideMs = 13, cutGroup = 14, cutBy = 15;
}

const kSamplerParams = <SamplerParamSpec>[
  SamplerParamSpec('startOffset', 'Início', 0, 1, 0),
  SamplerParamSpec('loopOn', 'Loop', 0, 1, 0, whole: true),
  SamplerParamSpec('loopStart', 'Loop início', 0, 1, 0),
  SamplerParamSpec('loopEnd', 'Loop fim', 0, 1, 1),
  SamplerParamSpec('pingPong', 'Ping-pong', 0, 1, 0, whole: true),
  SamplerParamSpec('declick', 'Declick', 0, 5, 1, whole: true),
  SamplerParamSpec('reverse', 'Reverso', 0, 1, 0, whole: true),
  SamplerParamSpec('rootNote', 'Nota raiz', 0, 127, 72, whole: true),
  SamplerParamSpec('fineCents', 'Fino', -100, 100, 0),
  SamplerParamSpec('pitchCents', 'Pitch', -200, 200, 0),
  SamplerParamSpec('maxVoices', 'Vozes', 0, 32, 0, whole: true),
  SamplerParamSpec('mono', 'Mono', 0, 1, 0, whole: true),
  SamplerParamSpec('porta', 'Porta', 0, 1, 0, whole: true),
  SamplerParamSpec('slideMs', 'Slide', 0, 2000, 0),
  SamplerParamSpec('cutGroup', 'Corta', 0, 32, 0, whole: true),
  SamplerParamSpec('cutBy', 'Cortado por', 0, 32, 0, whole: true),
];

/// Defaults per param (same as `kSamplerParams[i].defaultValue`).
const kSamplerDefaults = <double>[0, 0, 0, 1, 0, 1, 0, 72, 0, 0, 0, 0, 0, 0, 0, 0];

/// Declick modes (param 5), engine order.
const kDeclickModes = ['Nenhum', 'Só saída', 'Transiente', 'Genérico', 'Suave', 'Crossfade'];

const _names = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];

/// FL naming used by this engine: MIDI 72 = C5, 12 = C0.
String flNoteName(int midi) => '${_names[midi % 12]}${midi ~/ 12 - 1}';

/// Full list from a `sampler:{…}` map (missing keys → defaults; clamped).
List<double> normalisedSamplerParams(Map<String, num> m) {
  final ps = [
    for (final p in kSamplerParams)
      switch (m[p.key]) {
        final num v when v.isFinite => p.clamp(v.toDouble()),
        _ => p.defaultValue,
      },
  ];
  if (ps[SmP.loopStart] > ps[SmP.loopEnd]) ps[SmP.loopStart] = ps[SmP.loopEnd];
  return List.unmodifiable(ps);
}

/// Non-default params as a `sampler:{…}` map (empty when all default).
Map<String, double> samplerParamsToJson(List<double> ps) => {
      for (var i = 0; i < kSamplerParams.length && i < ps.length; i++)
        if (ps[i] != kSamplerParams[i].defaultValue) kSamplerParams[i].key: ps[i],
    };

/// Display text for param [n] at [v].
String formatSamplerParam(int n, double v) => switch (n) {
      SmP.startOffset || SmP.loopStart || SmP.loopEnd => '${(v * 100).round()} %',
      SmP.declick => kDeclickModes[v.round().clamp(0, 5)],
      SmP.rootNote => flNoteName(v.round()),
      SmP.fineCents || SmP.pitchCents => '${v > 0 ? '+' : ''}${v.round()} ct',
      SmP.maxVoices => v.round() == 0 ? '∞' : '${v.round()}',
      SmP.slideMs => '${v.round()} ms',
      SmP.cutGroup || SmP.cutBy => v.round() == 0 ? '—' : '${v.round()}',
      _ => v >= 0.5 ? 'Ligado' : 'Desligado',
    };
