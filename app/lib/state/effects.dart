import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Effect slots per mixer insert (engine `Mixer::kSlots`).
const kFxSlots = 10;

/// One effect parameter: normalised 0..1 in the engine, shown in units.
/// The mappings mirror engine/src/fx exactly.
@immutable
class FxParamSpec {
  const FxParamSpec(this.name, this.defaultValue, this.format, {this.steps = 0, this.toggle = false, this.hint});
  final String name;

  /// Normalised default (what a fresh `musian_fx_set` uses).
  final double defaultValue;
  final String Function(double v01) format;

  /// > 0: discrete parameter with this many positions.
  final int steps;

  /// Off/on switch (0 or 1), shown as a switch instead of a knob.
  final bool toggle;

  /// Shown in the hint bar while the mouse is over the control.
  final String? hint;
}

@immutable
class FxTypeSpec {
  const FxTypeSpec(this.id, this.name, this.params);
  final int id;
  final String name;
  final List<FxParamSpec> params;
  List<double> get defaults => [for (final p in params) p.defaultValue];
}

String _num(double x, int digits) => x.toStringAsFixed(digits);

/// 1234 Hz → "1.23 kHz", 440 → "440 Hz".
String formatHz(double hz) {
  if (hz >= 1000) {
    final k = hz / 1000;
    return '${_num(k, k >= 10 ? 1 : 2)} kHz';
  }
  return '${_num(hz, 0)} Hz';
}

String formatMs(double ms) => ms < 10 ? '${_num(ms, 1)} ms' : '${_num(ms, 0)} ms';
String formatDb(double db) => '${_num(db, 1)} dB';
String formatPct(double v) => '${_num(v * 100, 0)} %';

const kDelaySteps = ['1/32', '1/16', '1/16.', '1/8', '1/8.', '1/4', '1/4.', '1/2', '1 bar'];
const kFilterTypes = ['LP', 'HP', 'BP'];

/// Curves of the Saturation effect.
const kSaturationTypes = ['Fita', 'Válvula', 'Corte suave', 'Corte duro'];

double _exp(double lo, double ratio, double v) => lo * math.pow(ratio, v).toDouble();
/// Normalised value of [x] on the log range [lo]..[hi].
double _logv(double x, double lo, double hi) => math.log(x / lo) / math.log(hi / lo);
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
  FxTypeSpec(11, 'Chorus', [
    FxParamSpec('Taxa', _logv(0.8, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.5, formatPct),
    FxParamSpec('Atraso', 10 / 35, (v) => formatMs(5 + 35 * v)),
    FxParamSpec('Vozes', 1 / 3, (v) => '${1 + _step(v, 3)}', steps: 4),
    FxParamSpec('Estéreo', 1, formatPct),
    FxParamSpec('Mistura', 0.5, formatPct),
  ]),
  FxTypeSpec(12, 'Flanger', [
    FxParamSpec('Taxa', _logv(0.3, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.6, formatPct),
    FxParamSpec('Atraso', 0.5, (v) => formatMs(_exp(0.1, 100, v))),
    FxParamSpec('Feedback', 1.45 / 1.9, (v) => _signedPct(-95 + 190 * v)),
    FxParamSpec('Fase est.', 0.5, _degrees),
  ]),
  FxTypeSpec(13, 'Phaser', [
    FxParamSpec('Taxa', _logv(0.5, 0.05, 8), _lfoHz),
    FxParamSpec('Profund.', 0.5, formatPct),
    FxParamSpec('Centro', _logv(800, 100, 4000), (v) => formatHz(_exp(100, 40, v))),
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
        steps: 16, hint: 'Poucos bits silenciam sinais fracos: aumente o nível ou ligue o Dither'),
    FxParamSpec('Redução', _logv(4, 1, 50), (v) => '${_num(_exp(1, 50, v), 1)}x'),
    FxParamSpec('Dither', 0, _onOff,
        steps: 2, toggle: true, hint: 'Ruído que mantém sinais fracos audíveis com poucos bits'),
    FxParamSpec('Saída', 0.5, (v) => _signedDb(-24 + 48 * v),
        hint: 'Nível final  |  A entrada acima de 0 dB é cortada antes, em qualquer número de bits'),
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
];

/// Null for 0 (empty) or an unknown id.
FxTypeSpec? fxType(int id) {
  for (final t in kFxTypes) {
    if (t.id == id) return t;
  }
  return null;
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

  bool get isEmpty => type == 0;
  FxTypeSpec? get spec => fxType(type);
  String get displayName => name ?? spec?.name ?? '';

  FxSlot copyWith({String? name, bool clearName = false, bool? enabled, double? mix, List<double>? params}) =>
      FxSlot(
        type: type,
        name: clearName ? null : (name ?? this.name),
        enabled: enabled ?? this.enabled,
        mix: mix ?? this.mix,
        params: params ?? this.params,
      );

  @override
  bool operator ==(Object other) =>
      other is FxSlot &&
      other.type == type &&
      other.name == name &&
      other.enabled == enabled &&
      other.mix == mix &&
      listEquals(other.params, params);

  @override
  int get hashCode => Object.hash(type, name, enabled, mix, Object.hashAll(params));
}

const kEmptySlots = <FxSlot>[
  FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, //
  FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty, FxSlot.empty,
];
