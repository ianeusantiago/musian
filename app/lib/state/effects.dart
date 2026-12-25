import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

/// Effect slots per mixer insert (engine `Mixer::kSlots`).
const kFxSlots = 10;

/// One effect parameter: normalised 0..1 in the engine, shown in units.
/// The mappings mirror engine/src/fx exactly.
@immutable
class FxParamSpec {
  const FxParamSpec(this.name, this.defaultValue, this.format,
      {this.steps = 0, this.toggle = false, this.group, this.note});
  final String name;

  /// Section of the effect window the parameter belongs to ("Graves"), or null.
  final String? group;

  /// Extra sentence for the hint bar, or null.
  final String? note;

  /// Name that is unique in the effect: "Limiar – Graves".
  String get fullName => group == null ? name : '$name – $group';

  /// Normalised default (what a fresh `musian_fx_set` uses).
  final double defaultValue;
  final String Function(double v01) format;

  /// > 0: discrete parameter with this many positions.
  final int steps;

  /// Off/on switch (0 or 1), shown as a switch instead of a knob.
  final bool toggle;
}

/// Stands for the slot's Mix where a parameter index is expected.
const kFxMixParam = -1;
final kFxMixSpec = FxParamSpec('Mix', 1, formatPct);

const kFxWindowSize = Size(420, 220);

@immutable
class FxTypeSpec {
  const FxTypeSpec(this.id, this.name, this.params, {this.windowSize = kFxWindowSize});
  final int id;
  final String name;
  final List<FxParamSpec> params;

  /// Size the effect's window opens with.
  final Size windowSize;
  List<double> get defaults => [for (final p in params) p.defaultValue];
}

String _num(double x, int digits) => x.toStringAsFixed(digits);

/// 1234 Hz → "1.23 kHz", 440 → "440 Hz".
String formatHz(double hz) {
  if (hz >= 999.5) {
    final k = hz / 1000;
    return '${_num(k, k >= 10 ? 1 : 2)} kHz';
  }
  return '${_num(hz, 0)} Hz';
}

String formatMs(double ms) => ms < 9.95 ? '${_num(ms, 1)} ms' : '${_num(ms, 0)} ms';
String formatDb(double db) => '${_num(db, 1)} dB';
String formatPct(double v) => '${_num(v * 100, 0)} %';

const kDelaySteps = ['1/32', '1/16', '1/16.', '1/8', '1/8.', '1/4', '1/4.', '1/2', '1 bar'];
const kFilterTypes = ['LP', 'HP', 'BP'];

/// Curves of the Saturation effect.
const kSaturationTypes = ['Fita', 'Válvula', 'Corte suave', 'Corte duro'];

double _exp(double lo, double ratio, double v) => lo * math.pow(ratio, v).toDouble();
int _step(double v, int last) => (v * last).round().clamp(0, last);
String _onOff(double v) => v >= 0.5 ? 'Ligado' : 'Desligado';
String _lfoHz(double v) => '${_num(_exp(0.05, 160, v), 2)} Hz';
String _degrees(double v) => '${_num(180 * v, 0)}°';

/// Bipolar values: rounded first, so just under zero never reads "-0".
String _signedDb(double db) => formatDb((db * 10).round() / 10);
String _signedPct(double pct) => '${pct.round()} %';
String _panPct(double v) {
  final pct = (200 * v - 100).round();
  return pct == 0 ? 'Centro' : '${pct.abs()} % ${pct < 0 ? 'E' : 'D'}';
}

/// Normalised value of [x] on the log range [lo]..[hi].
double _log01(double x, double lo, double hi) => math.log(x / lo) / math.log(hi / lo);

// ---- parametric EQ (engine/src/fx/param_eq) ----

const kEqBandCount = 7;

/// Index of the output gain; band b's type, freq, gain, Q start at 4 * b.
const kEqOutput = kEqBandCount * 4;
const kEqGainRange = 18.0;
const kEqTypes = [
  'Desligado', 'Passa-baixa', 'Passa-alta', 'Passa-banda', //
  'Rejeita-banda', 'Shelf grave', 'Shelf agudo', 'Sino',
];

int eqTypeOf(double v) => (v * 7).round().clamp(0, 7);
double eqTypeNorm(int type) => type / 7;
double eqFreqOf(double v) => _exp(20, 1000, v);
double eqGainOf(double v) => -kEqGainRange + 2 * kEqGainRange * v;
double eqGainNorm(double db) => ((db + kEqGainRange) / (2 * kEqGainRange)).clamp(0.0, 1.0);
double eqQOf(double v) => _exp(0.1, 180, v);

/// Highest Q the engine lets a shelf use (more would ring up to +42 dB).
const kEqMaxShelfQ = 2.0;

/// The Q the band really has: [eqQOf], capped for shelves.
double eqEffectiveQ(int type, double v) =>
    type == 5 || type == 6 ? math.min(eqQOf(v), kEqMaxShelfQ) : eqQOf(v);

/// Shelves and bell use the band's gain; the other types ignore it.
bool eqTypeHasGain(int type) => type >= 5;

/// Magnitude response of a parametric EQ's normalised [params]: the Audio EQ
/// Cookbook biquads the engine's filters are equivalent to.
class EqResponse {
  EqResponse(List<double> params, this.rate)
      : outputDb = eqGainOf(params[kEqOutput]),
        _bands = [
          for (var b = 0; b < kEqBandCount; b++)
            _coeffs(eqTypeOf(params[b * 4]), eqFreqOf(params[b * 4 + 1]), eqGainOf(params[b * 4 + 2]),
                eqEffectiveQ(eqTypeOf(params[b * 4]), params[b * 4 + 3]), rate),
        ];

  static const floorDb = -150.0;
  final double rate, outputDb;
  final List<List<double>?> _bands; // b0 b1 b2 a0 a1 a2; null = passes through

  static List<double>? _coeffs(int type, double hz, double gain, double q, double rate) {
    if (type == 0 || (eqTypeHasGain(type) && gain == 0)) return null;
    final w = 2 * math.pi * math.min(hz, 0.49 * rate) / rate;
    final c = math.cos(w), al = math.sin(w) / (2 * q);
    final a = math.pow(10, gain / 40).toDouble(), sa = 2 * math.sqrt(a) * al;
    final p = a + 1, m = a - 1;
    return switch (type) {
      1 => [(1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al],
      2 => [(1 + c) / 2, -1 - c, (1 + c) / 2, 1 + al, -2 * c, 1 - al],
      3 => [al, 0, -al, 1 + al, -2 * c, 1 - al],
      4 => [1, -2 * c, 1, 1 + al, -2 * c, 1 - al],
      5 => [
          a * (p - m * c + sa), 2 * a * (m - p * c), a * (p - m * c - sa), //
          p + m * c + sa, -2 * (m + p * c), p + m * c - sa,
        ],
      6 => [
          a * (p + m * c + sa), -2 * a * (m + p * c), a * (p + m * c - sa), //
          p - m * c + sa, 2 * (m - p * c), p - m * c - sa,
        ],
      _ => [1 + al * a, -2 * c, 1 - al * a, 1 + al / a, -2 * c, 1 - al / a],
    };
  }

  /// False when the band changes nothing.
  bool active(int band) => _bands[band] != null;

  double bandDb(int band, double hz) {
    final k = _bands[band];
    if (k == null) return 0;
    final w = 2 * math.pi * hz / rate;
    final c1 = math.cos(w), s1 = math.sin(w), c2 = math.cos(2 * w), s2 = math.sin(2 * w);
    double mag2(double x0, double x1, double x2) {
      final re = x0 + x1 * c1 + x2 * c2, im = x1 * s1 + x2 * s2;
      return re * re + im * im;
    }

    final n = mag2(k[0], k[1], k[2]), d = mag2(k[3], k[4], k[5]);
    if (n <= 0 || d <= 0) return floorDb;
    return math.max(floorDb, 10 * math.log(n / d) / math.ln10);
  }

  double totalDb(double hz) {
    var db = outputDb;
    for (var b = 0; b < kEqBandCount; b++) {
      db += bandDb(b, hz);
    }
    return db;
  }
}

// ---- Visualizador (engine/src/fx/visualizer.h) ----

/// Its parameters: the panel's options, saved with the effect.
const kVisView = 0, kVisTime = 1, kVisTrigger = 2, kVisFft = 3;
const kVisSlope = 4, kVisHold = 5, kVisFloor = 6, kVisZoom = 7;
const kVisualizerType = 17;
const kVisViews = ['Onda', 'Espectro', 'Espectrograma', 'Estéreo', 'Níveis'];
const kVisFftSizes = [2048, 4096, 8192];
const kVisSlopes = [0.0, 3.0, 4.5];

int visViewOf(double v) => _step(v, kVisViews.length - 1);
double visTimeMsOf(double v) => _exp(5, 400, v);
int visFftOf(double v) => kVisFftSizes[_step(v, 2)];
double visSlopeOf(double v) => kVisSlopes[_step(v, 2)];
double visFloorOf(double v) => -120 + 60 * v;
double visZoomDbOf(double v) => 24 * v;

const _eqDefaultHz = [60.0, 150.0, 400.0, 1000.0, 2500.0, 6000.0, 12000.0];

final kFxTypes = <FxTypeSpec>[
  FxTypeSpec(1, 'Filter', [
    FxParamSpec('Tipo', 0, (v) => kFilterTypes[v < 1 / 3 ? 0 : (v < 2 / 3 ? 1 : 2)], steps: 3),
    FxParamSpec('Corte', 1, (v) => formatHz(_exp(20, 1000, v))),
    FxParamSpec('Resson.', 0.0218, (v) => 'Q ${_num(0.5 + 9.5 * v, 2)}'),
  ]),
  FxTypeSpec(2, 'Delay', [
    FxParamSpec('Tempo', 0.5, (v) => kDelaySteps[(v * 8).round().clamp(0, 8)], steps: 9),
    FxParamSpec('Feedback', 0.421, (v) => '${_num(95 * v, 0)} %'),
    FxParamSpec('Ping-pong', 1, (v) => v >= 0.5 ? 'Ligado' : 'Desligado', steps: 2),
    FxParamSpec('Corte alto', 0.694, (v) => formatHz(_exp(1000, 20, v))),
  ]),
  FxTypeSpec(3, 'Reverb', [
    FxParamSpec('Tamanho', 0.6, formatPct),
    FxParamSpec('Abafar', 0.5, formatPct),
    FxParamSpec('Pré-delay', 0.05, (v) => formatMs(200 * v)),
    FxParamSpec('Largura', 1, formatPct),
  ]),
  FxTypeSpec(4, 'Compressor', [
    FxParamSpec('Limiar', 0.7, (v) => formatDb(-60 + 60 * v)),
    FxParamSpec('Razão', 0.1579, (v) => '${_num(1 + 19 * v, 1)}:1'),
    FxParamSpec('Ataque', 0.6667, (v) => formatMs(_exp(0.1, 1000, v))),
    FxParamSpec('Liberação', 0.5396, (v) => formatMs(_exp(10, 100, v))),
    FxParamSpec('Ganho', 0, (v) => formatDb(24 * v)),
    FxParamSpec('Sidechain', 0, (v) => v >= 0.5 ? 'Ligado' : 'Desligado', steps: 2, toggle: true),
  ]),
  FxTypeSpec(5, 'Limiter', [
    FxParamSpec('Teto', 0.975, (v) => formatDb(-12 + 12 * v)),
    FxParamSpec('Liberação', 0.6295, (v) => formatMs(_exp(1, 500, v))),
  ]),
  FxTypeSpec(6, 'Distortion', [
    FxParamSpec('Drive', 0.3333, (v) => formatDb(36 * v)),
    FxParamSpec('Tom', 0.8295, (v) => formatHz(_exp(1000, 20, v))),
    FxParamSpec('Saída', 0.75, (v) => formatDb(-24 + 24 * v)),
  ]),
  FxTypeSpec(7, 'Parametric EQ', windowSize: const Size(780, 480), [
    for (var b = 0; b < kEqBandCount; b++) ...[
      FxParamSpec('Tipo', eqTypeNorm(b == 0 ? 5 : (b == kEqBandCount - 1 ? 6 : 7)),
          (v) => kEqTypes[eqTypeOf(v)], steps: 8, group: 'Banda ${b + 1}'),
      FxParamSpec('Freq.', _log01(_eqDefaultHz[b], 20, 20000), (v) => formatHz(eqFreqOf(v)),
          group: 'Banda ${b + 1}'),
      FxParamSpec('Ganho', 0.5, (v) => formatDb(eqGainOf(v)), group: 'Banda ${b + 1}'),
      FxParamSpec('Q', _log01(math.sqrt1_2, 0.1, 18), (v) => 'Q ${_num(eqQOf(v), 2)}',
          group: 'Banda ${b + 1}'),
    ],
    FxParamSpec('Saída', 0.5, (v) => formatDb(eqGainOf(v))),
  ]),
  FxTypeSpec(8, 'Multiband', windowSize: const Size(528, 380), [
    FxParamSpec('Grave|médio', 1 / 3, (v) => formatHz(_exp(20, 1000, v)), group: 'Divisão'),
    FxParamSpec('Médio|agudo', 2 / 3, (v) => formatHz(_exp(20, 1000, v)), group: 'Divisão'),
    for (final band in const ['Graves', 'Médios', 'Agudos']) ...[
      FxParamSpec('Limiar', 0.7, (v) => formatDb(-60 + 60 * v), group: band),
      FxParamSpec('Razão', 1 / 19, (v) => '${_num(1 + 19 * v, 1)}:1', group: band),
      FxParamSpec('Ganho', 0.5, (v) => formatDb(-18 + 36 * v), group: band),
    ],
    FxParamSpec('Ataque', 2 / 3, (v) => formatMs(_exp(0.1, 1000, v)), group: 'Geral'),
    FxParamSpec('Liberação', _log01(120, 10, 1000), (v) => formatMs(_exp(10, 100, v)), group: 'Geral'),
    FxParamSpec('Teto', 1, (v) => formatDb(-12 + 12 * v),
        group: 'Geral', note: 'Limitador sempre ativo: a saída nunca passa deste nível'),
  ]),
  FxTypeSpec(9, 'Gate', [
    FxParamSpec('Limiar', 0.5, (v) => formatDb(-80 + 80 * v)),
    FxParamSpec('Redução', 1, (v) => formatDb(80 * v)),
    FxParamSpec('Ataque', 1 / 3, (v) => formatMs(_exp(0.1, 1000, v))),
    FxParamSpec('Espera', 0.1, (v) => formatMs(10 + 500 * v)),
    FxParamSpec('Liberação', 0.5, (v) => formatMs(_exp(10, 100, v))),
    FxParamSpec('Sidechain', 0, _onOff, steps: 2, toggle: true),
  ]),
  FxTypeSpec(10, 'Transient', [
    FxParamSpec('Ataque', 0.5, (v) => _signedPct(200 * v - 100)),
    FxParamSpec('Sustain', 0.5, (v) => _signedPct(200 * v - 100)),
    FxParamSpec('Saída', 0.5, (v) => formatDb(-18 + 36 * v)),
  ]),
  FxTypeSpec(11, 'Chorus', [
    FxParamSpec('Taxa', _log01(0.8, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.5, formatPct),
    FxParamSpec('Atraso', 10 / 35, (v) => formatMs(5 + 35 * v)),
    FxParamSpec('Vozes', 1 / 3, (v) => '${1 + _step(v, 3)}', steps: 4),
    FxParamSpec('Estéreo', 1, formatPct),
    FxParamSpec('Mistura', 0.5, formatPct),
  ]),
  FxTypeSpec(12, 'Flanger', [
    FxParamSpec('Taxa', _log01(0.3, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.6, formatPct),
    FxParamSpec('Atraso', 0.5, (v) => formatMs(_exp(0.1, 100, v))),
    FxParamSpec('Feedback', 1.45 / 1.9, (v) => _signedPct(-95 + 190 * v)),
    FxParamSpec('Fase est.', 0.5, _degrees),
  ]),
  FxTypeSpec(13, 'Phaser', [
    FxParamSpec('Taxa', _log01(0.5, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.5, formatPct),
    FxParamSpec('Centro', _log01(800, 100, 4000), (v) => formatHz(_exp(100, 40, v))),
    FxParamSpec('Estágios', 0.2, (v) => '${2 + 2 * _step(v, 5)}', steps: 6),
    FxParamSpec('Feedback', 0.4 / 0.95, (v) => '${_num(95 * v, 0)} %'),
    FxParamSpec('Fase est.', 0.5, _degrees),
  ]),
  FxTypeSpec(14, 'Saturation', [
    FxParamSpec('Drive', 1 / 3, (v) => formatDb(36 * v)),
    FxParamSpec('Tipo', 0, (v) => kSaturationTypes[_step(v, 3)], steps: 4),
    FxParamSpec('Tom', 0.5, (v) => _signedDb(-6 + 12 * v)),
    FxParamSpec('Saída', 0.375, (v) => _signedDb(-24 + 48 * v)),
  ]),
  FxTypeSpec(15, 'Bitcrusher', [
    FxParamSpec('Bits', 7 / 15, (v) => _step(v, 15) == 0 ? '1 bit' : '${1 + _step(v, 15)} bits',
        steps: 16, note: 'Poucos bits silenciam sinais fracos: aumente o nível ou ligue o Dither'),
    FxParamSpec('Redução', _log01(4, 1, 50), (v) => '${_num(_exp(1, 50, v), 1)}x'),
    FxParamSpec('Dither', 0, _onOff,
        steps: 2, toggle: true, note: 'Ruído que mantém sinais fracos audíveis com poucos bits'),
    FxParamSpec('Saída', 0.5, (v) => _signedDb(-24 + 48 * v),
        note: 'Nível final  |  A entrada acima de 0 dB é cortada antes, em qualquer número de bits'),
  ]),
  FxTypeSpec(16, 'Utility', [
    FxParamSpec('Ganho', 0.5, (v) => _signedDb(-24 + 48 * v)),
    FxParamSpec('Pan', 0.5, _panPct),
    FxParamSpec('Largura', 0.5, (v) => formatPct(2 * v)),
    FxParamSpec('Mono', 0, _onOff, steps: 2, toggle: true),
    FxParamSpec('Inverter E', 0, _onOff, steps: 2, toggle: true),
    FxParamSpec('Inverter D', 0, _onOff, steps: 2, toggle: true),
    FxParamSpec('Trocar E/D', 0, _onOff, steps: 2, toggle: true),
  ]),
  FxTypeSpec(kVisualizerType, 'Visualizador', windowSize: const Size(640, 400), [
    FxParamSpec('Vista', 0, (v) => kVisViews[visViewOf(v)], steps: 5),
    FxParamSpec('Tempo', _log01(20, 5, 2000),
        (v) => visTimeMsOf(v) < 999.5 ? formatMs(visTimeMsOf(v)) : '${_num(visTimeMsOf(v) / 1000, 2)} s'),
    FxParamSpec('Gatilho', 1, _onOff,
        steps: 2, toggle: true, note: 'Prende a onda na subida pelo zero (até 200 ms na tela)'),
    FxParamSpec('FFT', 0.5, (v) => '${visFftOf(v)}', steps: 3, note: 'Maior: graves mais nítidos, resposta mais lenta'),
    FxParamSpec('Inclinação', 0, (v) => '${_num(visSlopeOf(v), visSlopeOf(v) == 4.5 ? 1 : 0)} dB/oit',
        steps: 3, note: 'Levanta os agudos, que na música têm menos energia'),
    FxParamSpec('Picos', 1, _onOff, steps: 2, toggle: true),
    FxParamSpec('Fundo', 0.5, (v) => '${_num(visFloorOf(v), 0)} dB'),
    FxParamSpec('Zoom', 0, (v) => formatDb(visZoomDbOf(v))),
  ]),
];

/// Effect picker groups, by effect id (every engine id has one, so an effect
/// only needs its [kFxTypes] entry).
const kFxCategories = <({String name, Set<int> ids})>[
  (name: 'Filtro e EQ', ids: {1, 7}),
  (name: 'Dinâmica', ids: {4, 5, 8, 9, 10}),
  (name: 'Tempo e espaço', ids: {2, 3}),
  (name: 'Modulação', ids: {11, 12, 13}),
  (name: 'Cor', ids: {6, 14, 15}),
  (name: 'Utilitários', ids: {16}),
  (name: 'Análise', ids: {kVisualizerType}),
];

/// Null for 0 (empty) or an unknown id.
FxTypeSpec? fxType(int id) {
  for (final t in kFxTypes) {
    if (t.id == id) return t;
  }
  return null;
}

/// Parameters and mix of an effect: what its states A and B, presets and
/// "Restaurar padrão" exchange.
@immutable
class FxState {
  const FxState(this.params, this.mix);
  final List<double> params;
  final double mix;

  @override
  bool operator ==(Object other) => other is FxState && other.mix == mix && listEquals(other.params, params);

  @override
  int get hashCode => Object.hash(mix, Object.hashAll(params));
}

/// One effect slot of an insert. [type] 0 = empty.
@immutable
class FxSlot {
  const FxSlot({
    this.type = 0,
    this.name,
    this.enabled = true,
    this.mix = 1,
    this.params = const [],
    this.colorIndex,
    this.other,
    this.onB = false,
  });

  /// A freshly loaded effect with default parameters.
  factory FxSlot.fresh(int type) => FxSlot(type: type, params: fxType(type)?.defaults ?? const []);

  static const empty = FxSlot();

  final int type;

  /// User name; null = the effect's display name.
  final String? name;
  final bool enabled;
  final double mix;
  final List<double> params;

  /// Index into the palette's `trackStrip`; null = none.
  final int? colorIndex;

  /// The state not in use: B, or A while [onB]. Null = never set (the same).
  final FxState? other;
  final bool onB;

  FxState get state => FxState(params, mix);

  bool get isEmpty => type == 0;
  FxTypeSpec? get spec => fxType(type);
  String get displayName => name ?? spec?.name ?? '';

  FxSlot copyWith({String? name, bool clearName = false, bool? enabled, double? mix, List<double>? params, int? colorIndex}) =>
      FxSlot(
        type: type,
        name: clearName ? null : (name ?? this.name),
        enabled: enabled ?? this.enabled,
        mix: mix ?? this.mix,
        params: params ?? this.params,
        colorIndex: colorIndex ?? this.colorIndex,
        other: other,
        onB: onB,
      );

  FxSlot withState(FxState s) => copyWith(params: s.params, mix: s.mix);
  FxSlot withOther(FxState? s, {bool? onB}) => FxSlot(
      type: type, name: name, enabled: enabled, mix: mix, params: params,
      colorIndex: colorIndex, other: s, onB: onB ?? this.onB);

  /// A ↔ B. The first time B starts as a copy of A.
  FxSlot get swapped => withState(other ?? state).withOther(state, onB: !onB);

  @override
  bool operator ==(Object other) =>
      other is FxSlot &&
      other.type == type &&
      other.name == name &&
      other.enabled == enabled &&
      other.mix == mix &&
      listEquals(other.params, params) &&
      other.colorIndex == colorIndex &&
      other.other == this.other &&
      other.onB == onB;

  @override
  int get hashCode => Object.hash(type, name, enabled, mix, Object.hashAll(params), colorIndex, other, onB);
}

const kEmptySlots = <FxSlot>[
  FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, //
  FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty,
];
