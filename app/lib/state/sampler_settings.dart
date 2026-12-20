import 'dart:math' as math;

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

/// Defaults per param: the 16 [kSamplerParams] then the 86 [kInsParams]
/// (same as `kAllSamplerParams[i].defaultValue`).
const kSamplerDefaults = <double>[
  0, 0, 0, 1, 0, 1, 0, 72, 0, 0, 0, 0, 0, 0, 0, 0, //
  ..._envDefaults, ..._envDefaults, ..._envDefaults, ..._envDefaults,
  ..._lfoDefaults, ..._lfoDefaults, ..._lfoDefaults, ..._lfoDefaults, ..._lfoDefaults,
  1, 0, 0,
];
const _envDefaults = <double>[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
const _lfoDefaults = <double>[0, 0.5, 0, 0, 0, 0, 0];

// ---- INS (envelopes, LFOs, filter): musian_channel_ins_param ----

/// INS param ids (engine order, see plan 17 task-1 report).
abstract final class InsP {
  static const on = 0, delay = 1, attack = 2, hold = 3, decay = 4, sustain = 5, release = 6;
  static const attackTension = 7, decayTension = 8, releaseTension = 9, amount = 10, tempo = 11;
  static const lfoAmount = 20, lfoSpeed = 21, lfoDelay = 22, lfoAttack = 23, lfoShape = 24;
  static const lfoTempo = 25, lfoGlobal = 26;

  /// Target 5 (filter / channel).
  static const modX = 0, modY = 1, filterType = 2;
}

/// Targets: 0 pan, 1 volume, 2 Mod X, 3 Mod Y, 4 pitch, 5 filter.
const kInsTargetKeys = ['pan', 'vol', 'modX', 'modY', 'pitch', 'filter'];
const kInsTargetLabels = ['PAN', 'VOL', 'MOD X', 'MOD Y', 'PITCH'];
const kInsFilterTarget = 5;

/// Flat index (into a channel's samplerParams) of envelope param [p] of
/// target [t] (1..4; pan has no envelope).
int insEnv(int t, int p) => 16 + (t - 1) * 12 + p;

/// Flat index of LFO param [p] (20..26) of target [t] (0..4).
int insLfo(int t, int p) => 64 + t * 7 + (p - InsP.lfoAmount);

/// Flat index of filter param [p] (0..2).
int insFilter(int p) => 99 + p;

/// Engine (target, param) of flat index [n] (≥ 16).
(int, int) insAddress(int n) {
  if (n >= 99) return (kInsFilterTarget, n - 99);
  if (n >= 64) return ((n - 64) ~/ 7, (n - 64) % 7 + InsP.lfoAmount);
  return ((n - 16) ~/ 12 + 1, (n - 16) % 12);
}

const _envKeys = [
  'on', 'delay', 'attack', 'hold', 'decay', 'sustain', 'release', //
  'attackTension', 'decayTension', 'releaseTension', 'amount', 'tempo',
];
const _envNames = [
  'Envelope', 'Delay', 'Attack', 'Hold', 'Decay', 'Sustain', 'Release', //
  'Tensão A', 'Tensão D', 'Tensão R', 'Quantidade', 'Tempo',
];
const _lfoKeys = ['lfoAmount', 'lfoSpeed', 'lfoDelay', 'lfoAttack', 'lfoShape', 'lfoTempo', 'lfoGlobal'];
const _lfoNames = ['Quantidade', 'Velocidade', 'Delay', 'Attack', 'Forma', 'Tempo', 'Global'];

/// Short knob label of flat INS index [n] (the spec name holds the target).
String insLabel(int n) {
  final (t, p) = insAddress(n);
  if (t == kInsFilterTarget) return const ['Mod X', 'Mod Y', 'Tipo'][p];
  return p >= InsP.lfoAmount ? _lfoNames[p - InsP.lfoAmount] : _envNames[p];
}

/// The 86 INS params; [SamplerParamSpec.key] is `target.param` (saved
/// nested as `ins:{target:{param:v}}`).
final List<SamplerParamSpec> kInsParams = List.unmodifiable([
  for (var t = 1; t <= 4; t++)
    for (var p = 0; p < 12; p++)
      SamplerParamSpec(
        '${kInsTargetKeys[t]}.${_envKeys[p]}',
        '${kInsTargetLabels[t]} ${p >= 7 && p <= 10 ? _envNames[p] : 'env ${_envNames[p].toLowerCase()}'}',
        p >= 7 && p <= 10 ? -1 : 0,
        1,
        p == InsP.sustain ? 1 : 0,
        whole: p == InsP.on || p == InsP.tempo,
      ),
  for (var t = 0; t <= 4; t++)
    for (var i = 0; i < 7; i++)
      SamplerParamSpec(
        '${kInsTargetKeys[t]}.${_lfoKeys[i]}',
        '${kInsTargetLabels[t]} LFO ${_lfoNames[i].toLowerCase()}',
        i == 0 ? -1 : 0,
        i == 4 ? 2 : 1,
        i == 1 ? 0.5 : 0,
        whole: i >= 4,
      ),
  const SamplerParamSpec('filter.modX', 'Mod X (corte)', 0, 1, 1),
  const SamplerParamSpec('filter.modY', 'Mod Y (ressonância)', 0, 1, 0),
  const SamplerParamSpec('filter.type', 'Tipo de filtro', 0, 7, 0, whole: true),
]);

/// [kSamplerParams] then [kInsParams] (index = flat param id).
final List<SamplerParamSpec> kAllSamplerParams = List.unmodifiable([...kSamplerParams, ...kInsParams]);

const kLfoShapes = ['Seno', 'Triângulo', 'Quadrada'];
const kFilterTypes = ['Fast LP', 'LP', 'BP', 'HP', 'Notch', 'LP x2', 'SVF LP', 'SVF LP x2'];

/// Envelope stage seconds (engine mapping) of normalised [v] for param [p].
double insEnvSeconds(int p, double v) =>
    (p == InsP.delay || p == InsP.hold ? 2 : 10) * v * v * v;

/// Declick modes (param 5), engine order.
const kDeclickModes = ['Nenhum', 'Só saída', 'Transiente', 'Genérico', 'Suave', 'Crossfade'];

const _names = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];

/// FL naming used by this engine: MIDI 72 = C5, 12 = C0.
String flNoteName(int midi) => '${_names[midi % 12]}${midi ~/ 12 - 1}';

/// Full list from a `sampler:{…}` map (missing keys → defaults; clamped).
/// INS values come from `m['ins']` (`{target:{param:v}}`), or flat
/// `target.param` keys.
List<double> normalisedSamplerParams(Map<String, Object?> m) {
  final ins = m['ins'];
  final flat = <String, Object?>{...m};
  if (ins is Map) {
    for (final t in ins.entries) {
      if (t.value is! Map) continue;
      for (final e in (t.value as Map).entries) {
        flat['${t.key}.${e.key}'] = e.value;
      }
    }
  }
  final ps = [
    for (final p in kAllSamplerParams)
      switch (flat[p.key]) {
        final num v when v.isFinite => p.clamp(v.toDouble()),
        _ => p.defaultValue,
      },
  ];
  if (ps[SmP.loopStart] > ps[SmP.loopEnd]) ps[SmP.loopStart] = ps[SmP.loopEnd];
  return List.unmodifiable(ps);
}

/// Non-default params as a `sampler:{…}` map (empty when all default);
/// INS ones nested under `ins:{target:{param:v}}`.
Map<String, Object> samplerParamsToJson(List<double> ps) {
  final out = <String, Object>{
    for (var i = 0; i < kSamplerParams.length && i < ps.length; i++)
      if (ps[i] != kSamplerParams[i].defaultValue) kSamplerParams[i].key: ps[i],
  };
  final ins = <String, Map<String, double>>{};
  for (var i = kSamplerParams.length; i < kAllSamplerParams.length && i < ps.length; i++) {
    final spec = kAllSamplerParams[i];
    if (ps[i] == spec.defaultValue) continue;
    final [t, k] = spec.key.split('.');
    (ins[t] ??= {})[k] = ps[i];
  }
  if (ins.isNotEmpty) out['ins'] = ins;
  return out;
}

String _pct(double v) => '${(v * 100).round()} %';

String _secs(double s) => s < 1 ? '${(s * 1000).round()} ms' : '${s.toStringAsFixed(2)} s';

String _num(double x) => x >= 10 ? x.toStringAsFixed(1) : x.toStringAsFixed(2);

/// Display text for INS param [n] at [v]; [ps] (the channel's params) picks
/// beats vs seconds for tempo-synced times.
String _formatIns(int n, double v, List<double>? ps) {
  final (t, p) = insAddress(n);
  if (t == kInsFilterTarget) {
    return p == InsP.filterType ? kFilterTypes[v.round().clamp(0, 7)] : _pct(v);
  }
  bool flag(int i) => ps != null && i < ps.length && ps[i] >= 0.5;
  switch (p) {
    case InsP.on || InsP.tempo || InsP.lfoTempo || InsP.lfoGlobal:
      return v >= 0.5 ? 'Ligado' : 'Desligado';
    case InsP.delay || InsP.attack || InsP.hold || InsP.decay || InsP.release:
      final s = insEnvSeconds(p, v);
      return flag(insEnv(t, InsP.tempo)) ? '${_num(s)} tempos' : _secs(s);
    case InsP.lfoDelay || InsP.lfoAttack:
      return _secs(2 * v * v * v);
    case InsP.lfoShape:
      return kLfoShapes[v.round().clamp(0, 2)];
    case InsP.lfoSpeed:
      if (flag(insLfo(t, InsP.lfoTempo))) {
        final bars = 8 * math.pow(128, -v).toDouble();
        return bars >= 1 ? '${_num(bars)} comp.' : '1/${(1 / bars).round()} comp.';
      }
      return '${_num(0.05 * math.pow(400, v).toDouble())} Hz';
    case InsP.amount when t == 4:
    case InsP.lfoAmount when t == 4:
      final st = v * 12;
      return '${st > 0 ? '+' : ''}${st.toStringAsFixed(1)} st';
    default:
      return '${v > 0 && p != InsP.sustain ? '+' : ''}${_pct(v)}';
  }
}

/// Display text for param [n] at [v] ([ps]: the channel's params, for INS
/// tempo-synced units).
String formatSamplerParam(int n, double v, [List<double>? ps]) => n >= kSamplerParams.length
    ? _formatIns(n, v, ps)
    : switch (n) {
      SmP.startOffset || SmP.loopStart || SmP.loopEnd => '${(v * 100).round()} %',
      SmP.declick => kDeclickModes[v.round().clamp(0, 5)],
      SmP.rootNote => flNoteName(v.round()),
      SmP.fineCents || SmP.pitchCents => '${v > 0 ? '+' : ''}${v.round()} ct',
      SmP.maxVoices => v.round() == 0 ? '∞' : '${v.round()}',
      SmP.slideMs => '${v.round()} ms',
      SmP.cutGroup || SmP.cutBy => v.round() == 0 ? '—' : '${v.round()}',
      _ => v >= 0.5 ? 'Ligado' : 'Desligado',
    };
