import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Effect slots per mixer insert (engine `Mixer::kSlots`).
const kFxSlots = 10;

/// One effect parameter: normalised 0..1 in the engine, shown in units.
/// The mappings mirror engine/src/fx exactly.
@immutable
class FxParamSpec {
  const FxParamSpec(this.name, this.defaultValue, this.format, {this.steps = 0, this.toggle = false});
  final String name;

  /// Normalised default (what a fresh `musian_fx_set` uses).
  final double defaultValue;
  final String Function(double v01) format;

  /// > 0: discrete parameter with this many positions.
  final int steps;

  /// Off/on switch (0 or 1), shown as a switch instead of a knob.
  final bool toggle;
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

double _exp(double lo, double ratio, double v) => lo * math.pow(ratio, v).toDouble();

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
