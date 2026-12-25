import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'automation.dart';
import 'channel_rack.dart';
import 'mixer.dart';

/// The last knob or fader the user moved, for "Automação do último controle".
class LastTouched {
  LastTouched(this.target, this.name, this.norm, this._fxType);
  final AutoTarget target;
  final String name;

  /// Its value 0..1, followed while it is on screen.
  double norm;
  final int _fxType;
}

class LastTouchedNotifier extends Notifier<LastTouched?> {
  @override
  LastTouched? build() => null;

  int _typeAt(AutoTarget t) {
    final m = ref.read(mixerProvider);
    if (t.a < 0 || t.a >= m.length || t.b < 0 || t.b >= m[t.a].slots.length) return 0;
    return m[t.a].slots[t.b].type;
  }

  void touch(AutoTarget t, String name, double norm) {
    final s = state;
    if (s != null && s.target == t && s.name == name) {
      s.norm = norm;
      return;
    }
    state = LastTouched(t, name, norm, t.kind == kAutoFxParam ? _typeAt(t) : 0);
  }

  void follow(AutoTarget t, double norm) {
    if (state case final s? when s.target == t) s.norm = norm;
  }

  /// Inserts changed places.
  void mapInserts(int Function(int insert) map) {
    if (state case final s?) state = LastTouched(s.target.mapInserts(map), s.name, s.norm, s._fxType);
  }

  void clear() => state = null;

  /// The control is still there: its channel, or that effect in its slot.
  bool get valid {
    final s = state;
    if (s == null) return false;
    if (s.target.onChannel) {
      final rack = ref.read(channelRackProvider.notifier);
      return rack.byId(rack.resolve(s.target.a)) != null;
    }
    return s.target.kind != kAutoFxParam || _typeAt(s.target) == s._fxType;
  }

  /// A flat automation clip of it at its value; one undo step.
  bool automate() {
    final s = state;
    if (s == null || !valid) return false;
    final t = s.target.onChannel
        ? s.target.withA(ref.read(channelRackProvider.notifier).resolve(s.target.a))
        : s.target;
    return ref.read(automationsProvider.notifier).createClip(t, s.name, s.norm) != null;
  }
}

final lastTouchedProvider = NotifierProvider<LastTouchedNotifier, LastTouched?>(LastTouchedNotifier.new);
