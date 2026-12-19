import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'effects.dart' show formatHz, formatMs, formatPct;

/// One Musian Synth parameter: normalised 0..1 in the engine, shown in
/// units. Index order and mappings mirror engine/src/synth/synth_params.h.
@immutable
class SynthParamSpec {
  const SynthParamSpec(this.name, this.defaultValue, this.format,
      {this.choices = const [], this.toggle = false});
  final String name;

  /// Normalised default (the engine's `kDefaults`).
  final double defaultValue;
  final String Function(double v01) format;

  /// Non-empty: discrete parameter, `idx = round(v * (n - 1))`.
  final List<String> choices;

  /// Off/on switch (`v >= 0.5`).
  final bool toggle;

  /// Normalised value of choice [i].
  double choiceValue(int i) => choices.length < 2 ? 0 : i / (choices.length - 1);

  int choiceIndex(double v) => (v * (choices.length - 1)).round().clamp(0, choices.length - 1);
}

const kSynthWaves = ['Seno', 'Triângulo', 'Quadrada', 'Serra', 'Ruído'];
const kSynthFilterTypes = ['LP', 'HP', 'BP'];
const kSynthLfoShapes = ['Seno', 'Triângulo', 'Quadrada'];
const kSynthLfoSync = ['1/16', '1/8', '1/4', '1/2', '1 bar', '2 bars'];
const kSynthLfoTargets = ['Volume', 'Pitch', 'Corte', 'Pan'];

String _fixed(double x, int d) => x.toStringAsFixed(d);

/// Seconds → "300 ms" / "1.20 s".
String formatSeconds(double s) => s < 1 ? formatMs(s * 1000) : '${_fixed(s, 2)} s';

String _signed(int n, String unit) => '${n > 0 ? '+' : ''}$n $unit';

/// Time params: `sec = max * v³`.
double synthNormToTime(double v, double max) => max * v * v * v;
double synthTimeToNorm(double sec, double max) =>
    sec <= 0 ? 0 : math.pow(sec / max, 1 / 3).toDouble().clamp(0.0, 1.0);

double _cutoffHz(double v) => 20 * math.pow(1000, v).toDouble();
double cutoffToNorm(double hz) => (math.log(hz / 20) / math.log(1000)).clamp(0.0, 1.0);
double _lfoHz(double v) => 0.05 * math.pow(600, v).toDouble();
double lfoRateToNorm(double hz) => (math.log(hz / 0.05) / math.log(600)).clamp(0.0, 1.0);

/// Coarse −24..+24 semitones.
double coarseToNorm(int st) => (st + 24) / 48;

/// Fine −100..+100 cents.
double fineToNorm(double ct) => (ct + 100) / 200;

String _choice(List<String> c, double v) => c[(v * (c.length - 1)).round().clamp(0, c.length - 1)];
String _onOff(double v) => v >= 0.5 ? 'Ligado' : 'Desligado';
String Function(double) _t(double max) => (v) => formatSeconds(synthNormToTime(v, max));

String _pan(double v) {
  final x = ((v * 2 - 1) * 100).round();
  return x == 0 ? 'C' : (x < 0 ? 'E ${-x}' : 'D $x');
}

String _bipolarPct(double v) => _signed(((v * 2 - 1) * 100).round(), '%');

String _hzSmall(double hz) => hz < 10 ? '${_fixed(hz, 2)} Hz' : '${_fixed(hz, 1)} Hz';

List<SynthParamSpec> _osc(double wave, double level) => [
      SynthParamSpec('Onda', wave, (v) => _choice(kSynthWaves, v), choices: kSynthWaves),
      SynthParamSpec('Nível', level, formatPct),
      SynthParamSpec('Coarse', 0.5, (v) => _signed((v * 48 - 24).round(), 'st')),
      SynthParamSpec('Fine', 0.5, (v) => _signed((v * 200 - 100).round(), 'ct')),
      SynthParamSpec('Detune', 0, (v) => '${(v * 50).round()} ct'),
      const SynthParamSpec('Pan', 0.5, _pan),
    ];

/// The 43 parameters, in engine index order.
final kSynthParams = <SynthParamSpec>[
  ..._osc(0.75, 1), // 0–5
  ..._osc(0.75, 0), // 6–11
  ..._osc(0.5, 0), // 12–17
  SynthParamSpec('Tipo', 0, (v) => _choice(kSynthFilterTypes, v), choices: kSynthFilterTypes), // 18
  SynthParamSpec('Corte', 1, (v) => formatHz(_cutoffHz(v))), // 19
  const SynthParamSpec('Resson.', 0, formatPct), // 20
  const SynthParamSpec('Key track', 0, formatPct), // 21
  const SynthParamSpec('Env', 0.5, _bipolarPct), // 22
  SynthParamSpec('Ataque', 0, _t(10)), // 23
  SynthParamSpec('Decay', 0.3107233, _t(10)), // 24
  const SynthParamSpec('Sustain', 0, formatPct), // 25
  SynthParamSpec('Release', 0.3107233, _t(10)), // 26
  SynthParamSpec('Delay', 0, _t(2)), // 27
  SynthParamSpec('Ataque', 0.0584804, _t(10)), // 28
  SynthParamSpec('Hold', 0, _t(2)), // 29
  SynthParamSpec('Decay', 0.3107233, _t(10)), // 30
  const SynthParamSpec('Sustain', 0.8, formatPct), // 31
  SynthParamSpec('Release', 0.2714418, _t(10)), // 32
  SynthParamSpec('Forma', 0, (v) => _choice(kSynthLfoShapes, v), choices: kSynthLfoShapes), // 33
  const SynthParamSpec('Tempo', 0, _onOff, toggle: true), // 34
  SynthParamSpec('Taxa', 0.7199, (v) => _hzSmall(_lfoHz(v))), // 35
  SynthParamSpec('Sync', 0.4, (v) => _choice(kSynthLfoSync, v), choices: kSynthLfoSync), // 36
  const SynthParamSpec('Quant.', 0, formatPct), // 37
  SynthParamSpec('Destino', 0, (v) => _choice(kSynthLfoTargets, v), choices: kSynthLfoTargets), // 38
  SynthParamSpec('Delay', 0, _t(2)), // 39
  const SynthParamSpec('Mono', 0, _onOff, toggle: true), // 40
  SynthParamSpec('Glide', 0, _t(1)), // 41
  const SynthParamSpec('Velocity', 0.7, formatPct), // 42
];

final kSynthDefaults = List<double>.unmodifiable([for (final p in kSynthParams) p.defaultValue]);

/// Window sections: title and param indices, in display order.
const kSynthSections = <(String, List<int>)>[
  ('Osc 1', [0, 1, 2, 3, 4, 5]),
  ('Osc 2', [6, 7, 8, 9, 10, 11]),
  ('Osc 3', [12, 13, 14, 15, 16, 17]),
  ('Filtro', [18, 19, 20, 21, 22, 23, 24, 25, 26]),
  ('Envelope', [27, 28, 29, 30, 31, 32]),
  ('LFO', [33, 34, 35, 36, 37, 38, 39]),
  ('Voz', [40, 41, 42]),
];

/// Param indices (engine `enum Param`).
abstract final class SP {
  static const osc1Wave = 0, osc1Level = 1, osc1Coarse = 2, osc1Fine = 3, osc1Detune = 4;
  static const osc2 = 6, osc3 = 12; // + offset within an oscillator
  static const wave = 0, level = 1, coarse = 2, fine = 3, detune = 4;
  static const filterType = 18, cutoff = 19, resonance = 20, keyTrack = 21, envAmount = 22;
  static const fAttack = 23, fDecay = 24, fSustain = 25, fRelease = 26;
  static const aDelay = 27, aAttack = 28, aHold = 29, aDecay = 30, aSustain = 31, aRelease = 32;
  static const lfoShape = 33, lfoTempo = 34, lfoRate = 35, lfoSync = 36, lfoAmount = 37;
  static const lfoTarget = 38, lfoDelay = 39, mono = 40, glide = 41, velocity = 42;
}

double _wave(int i) => i / (kSynthWaves.length - 1);

List<double> _preset(Map<int, double> set) {
  final p = List<double>.of(kSynthDefaults);
  set.forEach((i, v) => p[i] = v.clamp(0.0, 1.0));
  return List.unmodifiable(p);
}

/// Factory presets (full param lists). Users can't save presets yet.
final kSynthPresets = <String, List<double>>{
  'Init': kSynthDefaults,
  '808': _preset({
    SP.osc1Wave: _wave(0),
    SP.aAttack: 0,
    SP.aDecay: synthTimeToNorm(1.2, 10),
    SP.aSustain: 0,
    SP.aRelease: synthTimeToNorm(0.2, 10),
  }),
  'Sub Bass': _preset({
    SP.osc1Wave: _wave(0),
    SP.osc2 + SP.wave: _wave(1),
    SP.osc2 + SP.level: 0.3,
    SP.osc2 + SP.coarse: coarseToNorm(-12),
    SP.cutoff: cutoffToNorm(800),
    SP.aAttack: synthTimeToNorm(0.005, 10),
    SP.aSustain: 1,
    SP.aRelease: synthTimeToNorm(0.1, 10),
    SP.mono: 1,
    SP.glide: synthTimeToNorm(0.05, 1),
  }),
  'Pluck': _preset({
    SP.osc1Wave: _wave(3),
    SP.cutoff: cutoffToNorm(300),
    SP.resonance: 0.3,
    SP.envAmount: 0.8,
    SP.fDecay: synthTimeToNorm(0.2, 10),
    SP.fSustain: 0,
    SP.aDecay: synthTimeToNorm(0.4, 10),
    SP.aSustain: 0,
    SP.aRelease: synthTimeToNorm(0.15, 10),
  }),
  'Pad': _preset({
    SP.osc1Wave: _wave(3),
    SP.osc1Detune: 0.6,
    SP.osc2 + SP.wave: _wave(3),
    SP.osc2 + SP.level: 0.7,
    SP.osc2 + SP.fine: fineToNorm(7),
    SP.osc2 + SP.detune: 0.6,
    SP.cutoff: cutoffToNorm(2000),
    SP.aAttack: synthTimeToNorm(0.8, 10),
    SP.aDecay: synthTimeToNorm(1, 10),
    SP.aSustain: 0.8,
    SP.aRelease: synthTimeToNorm(1.5, 10),
    SP.lfoTarget: 2 / 3,
    SP.lfoAmount: 0.2,
    SP.lfoRate: lfoRateToNorm(0.3),
  }),
  'Lead': _preset({
    SP.osc1Wave: _wave(3),
    SP.osc2 + SP.wave: _wave(2),
    SP.osc2 + SP.level: 0.5,
    SP.osc2 + SP.coarse: coarseToNorm(12),
    SP.cutoff: cutoffToNorm(5000),
    SP.resonance: 0.2,
    SP.aAttack: synthTimeToNorm(0.005, 10),
    SP.aSustain: 0.9,
    SP.aRelease: synthTimeToNorm(0.15, 10),
    SP.lfoTarget: 1 / 3,
    SP.lfoAmount: 0.15,
    SP.lfoRate: lfoRateToNorm(5),
    SP.lfoDelay: synthTimeToNorm(0.3, 2),
    SP.mono: 1,
    SP.glide: synthTimeToNorm(0.08, 1),
  }),
  'Bell': _preset({
    SP.osc1Wave: _wave(0),
    SP.osc2 + SP.wave: _wave(0),
    SP.osc2 + SP.level: 0.5,
    SP.osc2 + SP.coarse: coarseToNorm(19),
    SP.osc3 + SP.wave: _wave(0),
    SP.osc3 + SP.level: 0.25,
    SP.osc3 + SP.coarse: coarseToNorm(24),
    SP.aAttack: 0,
    SP.aDecay: synthTimeToNorm(2.5, 10),
    SP.aSustain: 0,
    SP.aRelease: synthTimeToNorm(1.5, 10),
  }),
};

/// [params] padded with defaults / cut to the catalog length, clamped 0..1.
List<double> normalisedSynthParams(List<double> params) => List.unmodifiable([
      for (var i = 0; i < kSynthParams.length; i++)
        i < params.length && params[i].isFinite
            ? params[i].clamp(0.0, 1.0)
            : kSynthDefaults[i],
    ]);
