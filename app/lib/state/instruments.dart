import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../project/musian_file.dart' show sampleFileName;
import 'channel_rack.dart';
import 'effects.dart' show formatHz, formatPct;
import 'synth.dart' show coarseToNorm, fineToNorm, formatSeconds, synthNormToTime, synthTimeToNorm;

/// One instrument parameter: normalised 0..1 in the engine, shown in units.
/// Order and mappings mirror engine/src/instruments/*.h.
@immutable
class InstrumentParamSpec {
  const InstrumentParamSpec(this.name, this.defaultValue, this.format,
      {this.label, this.choices = const [], this.toggle = false});

  /// Full name (undo step, automation, hint).
  final String name;

  /// Short name under the knob (default: [name]).
  final String? label;
  final double defaultValue;
  final String Function(double v01) format;

  /// Non-empty: discrete parameter, `idx = round(v * (n - 1))`.
  final List<String> choices;

  /// Off/on switch (`v >= 0.5`).
  final bool toggle;

  double choiceValue(int i) => choices.length < 2 ? 0 : i / (choices.length - 1);
  int choiceIndex(double v) => (v * (choices.length - 1)).round().clamp(0, choices.length - 1);
}

/// One sample of a Drum Pads pad, heard for velocities [lo] <= v < [hi]
/// (hi = 1 includes 1). In a document [path] is the sample key.
@immutable
class PadLayer {
  const PadLayer(this.path, [this.lo = 0, this.hi = 1]);
  final String path;
  final double lo, hi;

  PadLayer withRange(double lo, double hi) => PadLayer(path, lo, hi);
  PadLayer withPath(String path) => PadLayer(path, lo, hi);

  @override
  bool operator ==(Object other) => other is PadLayer && other.path == path && other.lo == lo && other.hi == hi;
  @override
  int get hashCode => Object.hash(path, lo, hi);
}

const kPadCount = 16;
const kPadLayers = 4;

/// Smallest velocity range of a layer: one MIDI velocity.
const kPadMinRange = 1 / 127;

/// What a pad has besides its params: its mixer insert and its samples.
@immutable
class PadModel {
  const PadModel({this.insert = -1, this.layers = const [null, null, null, null]});

  /// -1 = the channel's.
  final int insert;

  /// [kPadLayers] slots; null = empty.
  final List<PadLayer?> layers;

  bool get hasSamples => layers.any((l) => l != null);

  /// The first sample, which names the pad.
  PadLayer? get first {
    for (final l in layers) {
      if (l != null) return l;
    }
    return null;
  }

  PadModel withInsert(int insert) => PadModel(insert: insert, layers: layers);
  PadModel withLayer(int i, PadLayer? l) =>
      PadModel(insert: insert, layers: List.unmodifiable([...layers]..[i] = l));

  @override
  bool operator ==(Object other) =>
      other is PadModel && other.insert == insert && listEquals(other.layers, layers);
  @override
  int get hashCode => Object.hash(insert, Object.hashAll(layers));
}

final kEmptyPads = List<PadModel>.unmodifiable(List.filled(kPadCount, const PadModel()));

/// Some params and pads of an instrument, set together as one undo step.
@immutable
class InstrumentPatch {
  const InstrumentPatch({this.params = const {}, this.pads = const {}});
  final Map<int, double> params;
  final Map<int, PadModel> pads;
}

/// An instrument of the Channel Rack.
class InstrumentSpec {
  const InstrumentSpec({
    required this.id,
    required this.type,
    required this.engineType,
    required this.name,
    required this.category,
    required this.params,
    required this.presets,
  });

  /// Stable id in catalogues and favourites.
  final String id;

  /// Stable name in project files and presets.
  final String type;
  final int engineType;
  final String name, category;
  final List<InstrumentParamSpec> params;

  /// Factory presets.
  final Map<String, InstrumentPatch> presets;

  bool get hasPads => type == kDrumPadsType;

  /// It has the sampler's envelopes, LFOs and filter (INS).
  bool get hasIns => type == kTriOscType;

  List<double> get defaults => [for (final p in params) p.defaultValue];

  /// Adds a channel of it to the rack (one undo step); its id.
  int add(ChannelRack rack) => rack.addInstrumentUndoable(this);
}

const kKickType = 'kick', kTriOscType = 'triosc', kDrumPadsType = 'drumpads';

final kInstruments = <InstrumentSpec>[
  InstrumentSpec(
      id: 'inst.kick',
      type: kKickType,
      engineType: 2,
      name: 'Musian Kick',
      category: 'Bateria',
      params: kKickParams,
      presets: kKickPresets),
  InstrumentSpec(
      id: 'inst.triosc',
      type: kTriOscType,
      engineType: 3,
      name: 'Tri Osc',
      category: 'Sintetizador',
      params: kTriOscParams,
      presets: kTriOscPresets),
  InstrumentSpec(
      id: 'inst.drumpads',
      type: kDrumPadsType,
      engineType: 4,
      name: 'Drum Pads',
      category: 'Bateria',
      params: kDrumPadsParams,
      presets: kDrumPadsPresets),
];

InstrumentSpec? instrumentOfType(String type) {
  for (final s in kInstruments) {
    if (s.type == type) return s;
  }
  return null;
}

/// [params] padded with defaults / cut to the instrument's, clamped 0..1.
List<double> normalisedInstrumentParams(InstrumentSpec spec, List<double> params) => List.unmodifiable([
      for (final (i, p) in spec.params.indexed)
        i < params.length && params[i].isFinite ? params[i].clamp(0.0, 1.0) : p.defaultValue,
    ]);

// ---- presets and files ----

/// Everything [c]'s instrument is set to (params, pads and their samples) as
/// JSON; [importInstrument] is its inverse. [sample] turns a sample path into
/// what is written (default: the path).
Map<String, Object?> exportInstrument(ChannelModel c, {String Function(String path)? sample}) => {
      'params': c.instrumentParams,
      if (c.pads.isNotEmpty) 'pads': padsToJson(c.pads, sample: sample),
    };

/// The patch that puts everything in [json] into a [spec] channel. Throws
/// [FormatException].
InstrumentPatch importInstrument(InstrumentSpec spec, Map json) {
  final params = normalisedInstrumentParams(spec, instrumentParamsFromJson(json['params']));
  return InstrumentPatch(
    params: params.asMap(),
    pads: spec.hasPads ? padsFromJson(json['pads']).asMap() : const {},
  );
}

List<double> instrumentParamsFromJson(Object? raw) {
  if (raw == null) return const [];
  if (raw is! List) throw const FormatException('"params" must be a list');
  return [
    for (final v in raw) v is num ? v.toDouble() : throw const FormatException('"params" holds a non-number'),
  ];
}

/// Only pads with something set.
List<Object?> padsToJson(List<PadModel> pads, {String Function(String path)? sample}) => [
      for (final (i, p) in pads.indexed)
        if (p != const PadModel())
          {
            'pad': i,
            if (p.insert != -1) 'insert': p.insert,
            if (p.hasSamples)
              'layers': [
                for (final (k, l) in p.layers.indexed)
                  if (l != null) {'layer': k, 'sample': sample?.call(l.path) ?? l.path, 'lo': l.lo, 'hi': l.hi},
              ],
          },
    ];

List<PadModel> padsFromJson(Object? raw) {
  if (raw == null) return kEmptyPads;
  const bad = FormatException('"pads" is damaged');
  if (raw is! List) throw bad;
  final out = List.of(kEmptyPads);
  for (final p in raw) {
    if (p is! Map) throw bad;
    final i = p['pad'], insert = p['insert'] ?? -1, layers = p['layers'] ?? const [];
    if (i is! int || i < 0 || i >= kPadCount || insert is! int || layers is! List) throw bad;
    var m = PadModel(insert: insert);
    for (final l in layers) {
      if (l is! Map) throw bad;
      final k = l['layer'], s = l['sample'], lo = l['lo'] ?? 0, hi = l['hi'] ?? 1;
      if (k is! int || k < 0 || k >= kPadLayers || s is! String || lo is! num || hi is! num) throw bad;
      if (!(lo >= 0 && lo < hi && hi <= 1)) throw bad;
      m = m.withLayer(k, PadLayer(s, lo.toDouble(), hi.toDouble()));
    }
    out[i] = m;
  }
  return List.unmodifiable(out);
}

// ---- formats ----

String _signed(num n, String unit) => '${n > 0 ? '+' : ''}$n $unit';
String _pan(double v) {
  final x = ((v * 2 - 1) * 100).round();
  return x == 0 ? 'C' : (x < 0 ? 'E ${-x}' : 'D $x');
}

String _onOff(double v) => v >= 0.5 ? 'Ligado' : 'Desligado';
String _cents(double v) => _signed((v * 200 - 100).round(), 'ct');
String _degrees(double v) => '${(v * 360).round()}°';
String _gain(double v) => formatPct(1.25 * v);
double _exp(double lo, double ratio, double v) => lo * math.pow(ratio, v);
double _log(double lo, double ratio, double x) => (math.log(x / lo) / math.log(ratio)).clamp(0.0, 1.0);

// ---- Kick ----

abstract final class KickP {
  static const maxHz = 0, minHz = 1, pitchDecay = 2, volDecay = 3, hold = 4, click = 5, clickTone = 6;
  static const drive = 7, output = 8, keyTrack = 9, velocity = 10;
}

double kickMaxHz(double v) => _exp(100, 40, v);
double kickMinHz(double v) => _exp(20, 10, v);
double kickPitchDecay(double v) => math.max(0.001, synthNormToTime(v, 2));
double kickVolDecay(double v) => math.max(0.005, synthNormToTime(v, 4));
double kickHold(double v) => synthNormToTime(v, 0.5);

/// The kick's frequency [t] seconds after the hit (no key tracking).
double kickHzAt(List<double> p, double t) {
  final lo = kickMinHz(p[KickP.minHz]);
  return lo + (kickMaxHz(p[KickP.maxHz]) - lo) * math.exp(-5 * t / kickPitchDecay(p[KickP.pitchDecay]));
}

/// Its volume (0..1) at [t], without the click.
double kickLevelAt(List<double> p, double t) {
  final x = t - kickHold(p[KickP.hold]);
  return x <= 0 ? 1 : math.exp(-6.9078 * x / kickVolDecay(p[KickP.volDecay]));
}

final kKickParams = List<InstrumentParamSpec>.unmodifiable([
  InstrumentParamSpec('Frequência máxima', 0.3758046, (v) => formatHz(kickMaxHz(v)), label: 'Máx'),
  InstrumentParamSpec('Frequência mínima', 0.39794, (v) => formatHz(kickMinHz(v)), label: 'Mín'),
  InstrumentParamSpec('Queda do pitch', 0.3914868, (v) => formatSeconds(kickPitchDecay(v)), label: 'Queda pitch'),
  InstrumentParamSpec('Queda do volume', 0.5, (v) => formatSeconds(kickVolDecay(v)), label: 'Queda vol.'),
  InstrumentParamSpec('Sustentação', 0.3419952, (v) => formatSeconds(kickHold(v)), label: 'Sustent.'),
  const InstrumentParamSpec('Clique', 0.3, formatPct),
  InstrumentParamSpec('Tom do clique', 0.5, (v) => formatHz(_exp(500, 16, v)), label: 'Tom clique'),
  const InstrumentParamSpec('Distorção', 0.2, formatPct),
  const InstrumentParamSpec('Saída', 0.8, _gain),
  const InstrumentParamSpec('Seguir as notas', 0, _onOff, label: 'Notas', toggle: true),
  const InstrumentParamSpec('Força da nota', 0.7, formatPct, label: 'Força'),
]);

InstrumentPatch _patch(List<InstrumentParamSpec> specs, Map<int, double> set) => InstrumentPatch(params: {
      for (final (i, p) in specs.indexed) i: (set[i] ?? p.defaultValue).clamp(0.0, 1.0),
    });

InstrumentPatch _kick(double max, double min, double pitch, double decay,
        {double hold = .02, double click = .3, double tone = 2000, double drive = .2, double out = .8}) =>
    _patch(kKickParams, {
      KickP.maxHz: _log(100, 40, max),
      KickP.minHz: _log(20, 10, min),
      KickP.pitchDecay: synthTimeToNorm(pitch, 2),
      KickP.volDecay: synthTimeToNorm(decay, 4),
      KickP.hold: synthTimeToNorm(hold, .5),
      KickP.click: click,
      KickP.clickTone: _log(500, 16, tone),
      KickP.drive: drive,
      KickP.output: out,
    });

final kKickPresets = <String, InstrumentPatch>{
  'Padrão': _patch(kKickParams, const {}),
  'Grave longo': _kick(220, 42, .09, 1.6, hold: .05, click: .12, drive: .1),
  'Seco': _kick(500, 58, .05, .18, hold: .005, click: .45, tone: 3000, drive: .15),
  'Pista': _kick(900, 48, .11, .38, hold: .03, click: .5, tone: 4000, drive: .35),
  'Distorcido': _kick(1200, 46, .16, .5, hold: .08, click: .4, tone: 5000, drive: .8, out: .65),
  'Macio': _kick(180, 50, .12, .35, hold: .01, click: .05, tone: 900, drive: .05),
  'Pele': _kick(300, 65, .04, .25, click: .7, tone: 1500, drive: .1),
};

// ---- Tri Osc ----

/// Param offsets within an oscillator; oscillator `o` starts at `o * count`.
abstract final class TriP {
  static const wave = 0, volume = 1, pan = 2, coarse = 3, fine = 4, phase = 5, detune = 6, stereoPhase = 7;
  static const invert = 8, count = 9, phaseRandom = 27, modulate = 28;
}

const kTriOscWaves = ['Seno', 'Triângulo', 'Quadrada', 'Serra', 'Serra suave', 'Ruído'];

/// Wave [i]'s value at phase [p] (0..1), for its picture.
double triOscWaveAt(int i, double p) {
  final x = p - p.floorToDouble();
  switch (i) {
    case 0:
      return math.sin(2 * math.pi * x);
    case 1:
      return x < .25 ? 4 * x : (x < .75 ? 2 - 4 * x : 4 * x - 4);
    case 2:
      return x < .5 ? 1 : -1;
    case 3:
      return 2 * x - 1;
    case 4:
      var s = 0.0;
      for (var k = 1; k <= 24; k++) {
        s -= math.sin(2 * math.pi * k * x) / (k * math.sqrt(1 + (k / 5) * (k / 5)));
      }
      return s * 2 / math.pi;
    default:
      final n = math.sin((x * 64).floor() * 127.1 + 3.7) * 43758.5453;
      return 2 * (n - n.floorToDouble()) - 1;
  }
}

List<InstrumentParamSpec> _osc(int n, double wave, double volume) => [
      InstrumentParamSpec('Onda $n', wave, (v) => kTriOscWaves[(v * 5).round().clamp(0, 5)],
          label: 'Onda', choices: kTriOscWaves),
      InstrumentParamSpec('Volume $n', volume, formatPct, label: 'Volume'),
      InstrumentParamSpec('Pan $n', 0.5, _pan, label: 'Pan'),
      InstrumentParamSpec('Semitons $n', 0.5, (v) => _signed((v * 48 - 24).round(), 'st'), label: 'Semitons'),
      InstrumentParamSpec('Afinação fina $n', 0.5, _cents, label: 'Fina'),
      InstrumentParamSpec('Fase $n', 0, _degrees, label: 'Fase'),
      InstrumentParamSpec('Desafinação estéreo $n', 0.5, _cents, label: 'Desaf. E/D'),
      InstrumentParamSpec('Fase estéreo $n', 0, _degrees, label: 'Fase E/D'),
      InstrumentParamSpec('Inverter $n', 0, _onOff, label: 'Inverter', toggle: true),
    ];

final kTriOscParams = List<InstrumentParamSpec>.unmodifiable([
  ..._osc(1, .6, 1),
  ..._osc(2, .4, 0),
  ..._osc(3, 0, 0),
  const InstrumentParamSpec('Fase aleatória', 0, formatPct, label: 'Fase aleat.'),
  const InstrumentParamSpec('Osc 3 modula 1 e 2', 0, _onOff, label: 'Osc 3 modula', toggle: true),
]);

Map<int, double> _o(int o, int wave, double vol,
        {double pan = .5, int st = 0, double ct = 0, double detune = 0, double phase = 0, double sphase = 0}) =>
    {
      o * TriP.count + TriP.wave: wave / 5,
      o * TriP.count + TriP.volume: vol,
      o * TriP.count + TriP.pan: pan,
      o * TriP.count + TriP.coarse: coarseToNorm(st),
      o * TriP.count + TriP.fine: fineToNorm(ct),
      o * TriP.count + TriP.detune: fineToNorm(detune),
      o * TriP.count + TriP.phase: phase,
      o * TriP.count + TriP.stereoPhase: sphase,
    };

final kTriOscPresets = <String, InstrumentPatch>{
  'Padrão': _patch(kTriOscParams, const {}),
  'Serras largas': _patch(kTriOscParams, {
    ..._o(0, 3, .7, detune: 8),
    ..._o(1, 3, .6, ct: 9, detune: -12),
    ..._o(2, 3, .6, ct: -9, detune: 14),
    TriP.phaseRandom: 1,
  }),
  'Baixo redondo': _patch(kTriOscParams, {..._o(0, 4, .8, st: -12), ..._o(1, 0, .7, st: -24)}),
  'Órgão': _patch(kTriOscParams, {..._o(0, 0, .8), ..._o(1, 0, .5, st: 12), ..._o(2, 0, .35, st: 19)}),
  'Sino metálico': _patch(kTriOscParams, {
    ..._o(0, 0, .8),
    ..._o(1, 0, .4, st: 12),
    ..._o(2, 0, .5, st: 19, ct: 6),
    TriP.modulate: 1,
  }),
  'Quadrada oca': _patch(kTriOscParams, {..._o(0, 2, .6, sphase: .25), ..._o(1, 2, .4, st: 12, ct: 5)}),
  'Vento': _patch(kTriOscParams, {..._o(0, 5, .3, sphase: .5), ..._o(1, 1, .4, detune: 6)}),
};

// ---- Drum Pads ----

/// Param offsets within a pad; pad `p` starts at `p * count`.
abstract final class PadP {
  static const note = 0, volume = 1, pan = 2, tune = 3, decay = 4, choke = 5, source = 6, tone = 7;
  static const character = 8, count = 9, output = 144;

  /// [source] of a pad that plays its samples.
  static const samples = 10 / 15;
}

const kPadSamplesSource = 10;
const kPadSources = [
  'Bumbo', 'Caixa', 'Palmas', 'Chimbal', 'Chimbal ab.', 'Tom', 'Aro', 'Cowbell', 'Prato', 'Shaker', 'Samples', //
];

int padNote(List<double> params, int pad) => (params[pad * PadP.count + PadP.note] * 127).round();
int padSource(List<double> params, int pad) => (params[pad * PadP.count + PadP.source] * 15).round();

/// The pad's name: its piece, or the file of its first sample.
String padName(ChannelModel c, int pad) {
  final s = padSource(c.instrumentParams, pad);
  if (s != kPadSamplesSource) return s < kPadSources.length ? kPadSources[s] : 'Vazio';
  final l = c.pads[pad].first;
  if (l == null) return 'Vazio';
  final file = sampleFileName(l.path);
  final dot = file.lastIndexOf('.');
  return dot > 0 ? file.substring(0, dot) : file;
}

/// Note -> name of the pad it plays (the first one), for the Piano Roll keys.
/// Empty for a channel that is not Drum Pads.
Map<int, String> padNamesOf(ChannelModel c) {
  if (c.instrument?.hasPads != true) return const {};
  final out = <int, String>{};
  for (var i = 0; i < kPadCount; i++) {
    out.putIfAbsent(padNote(c.instrumentParams, i), () => padName(c, i));
  }
  return out;
}

/// piece, tune (st), decay, tone, character, choke group.
typedef _Pad = (int, double, double, double, double, int);

const List<_Pad> _kit = [
  (0, 0, .5, .5, .5, 0), (6, 0, .5, .5, .5, 0), (1, 0, .5, .5, .5, 0), (2, 0, .5, .5, .5, 0), //
  (1, 3, .4, .8, .3, 0), (5, -5, .6, .5, .5, 0), (3, 0, .5, .5, .5, 1), (5, 0, .5, .5, .5, 0),
  (3, -2, .3, .3, .7, 1), (5, 5, .45, .5, .5, 0), (4, 0, .5, .5, .5, 1), (0, -2, .65, .3, .8, 0),
  (8, 0, .5, .5, .5, 0), (7, 0, .5, .5, .5, 0), (9, 0, .5, .5, .5, 0), (8, -4, .4, .3, .8, 0),
];

/// Defaults of a pad's params in [k].
List<double> _padDefaults(int i, _Pad k) =>
    [(72 + i) / 127, .8, .5, (k.$2 + 24) / 48, k.$3, k.$6 / 16, k.$1 / 15, k.$4, k.$5];

final kDrumPadsParams = List<InstrumentParamSpec>.unmodifiable([
  for (final (i, k) in _kit.indexed) ..._padSpecs(i, _padDefaults(i, k)),
  const InstrumentParamSpec('Saída', 0.8, _gain),
]);

List<InstrumentParamSpec> _padSpecs(int i, List<double> d) => [
      InstrumentParamSpec('Pad ${i + 1}: nota', d[0], (v) => '${(v * 127).round()}', label: 'Nota'),
      InstrumentParamSpec('Pad ${i + 1}: volume', d[1], _gain, label: 'Volume'),
      InstrumentParamSpec('Pad ${i + 1}: pan', d[2], _pan, label: 'Pan'),
      InstrumentParamSpec('Pad ${i + 1}: afinação', d[3], (v) => '${(v * 48 - 24).toStringAsFixed(1)} st',
          label: 'Afinação'),
      InstrumentParamSpec('Pad ${i + 1}: queda', d[4], formatPct, label: 'Queda'),
      InstrumentParamSpec('Pad ${i + 1}: grupo de corte', d[5], (v) {
        final g = (v * 16).round();
        return g == 0 ? '—' : '$g';
      }, label: 'Corte'),
      InstrumentParamSpec('Pad ${i + 1}: som', d[6],
          (v) => (v * 15).round() < kPadSources.length ? kPadSources[(v * 15).round()] : 'Vazio',
          label: 'Som'),
      InstrumentParamSpec('Pad ${i + 1}: brilho', d[7], formatPct, label: 'Brilho'),
      InstrumentParamSpec('Pad ${i + 1}: caráter', d[8], formatPct, label: 'Caráter'),
    ];

/// A kit of pieces: the pads' notes, volumes and pans are the default ones
/// unless [set] says otherwise; samples are taken out, inserts stay.
InstrumentPatch _drumKit(_Pad Function(int i, _Pad k) f, [Map<int, double> set = const {}]) =>
    _patch(kDrumPadsParams, {
      for (final (i, k) in _kit.indexed)
        for (final (n, v) in _padDefaults(i, f(i, k)).indexed) i * PadP.count + n: v,
      ...set,
    });

double _c(double v) => v.clamp(0.0, 1.0);

/// Factory kits. [ChannelRack.applyInstrumentPreset] empties the pads' sample
/// slots with them.
final kDrumPadsPresets = <String, InstrumentPatch>{
  'Kit padrão': _drumKit((i, k) => k),
  'Kit eletrônico': _drumKit((i, k) => switch (k.$1) {
        0 => (0, k.$2 - 3, .8, .3, .3, 0),
        1 => (1, k.$2 + 2, .45, .7, .2, 0),
        5 => (5, k.$2 + 2, .7, .3, .2, 0),
        _ => (k.$1, k.$2 + 1, _c(k.$3 - .05), .7, .3, k.$6),
      }),
  'Kit seco': _drumKit((i, k) => (k.$1, k.$2, _c(k.$3 - .2), .45, .6, k.$6)),
  'Kit pesado': _drumKit((i, k) => (k.$1, k.$2 - 4, _c(k.$3 + .15), .4, .9, k.$6), {PadP.output: .7}),
  'Kit de rua': _drumKit((i, k) => switch (k.$1) {
        3 => (3, k.$2 + 4, .3, .9, .4, 1),
        4 => (4, k.$2 + 3, .4, .9, .4, 1),
        0 => (0, k.$2 - 5, .9, .2, .7, 0),
        _ => (k.$1, k.$2 + 1, k.$3, .7, .7, k.$6),
      }),
  'Kit empoeirado': _drumKit((i, k) => (k.$1, k.$2 - 2, _c(k.$3 - .1), .15, .8, k.$6)),
};
