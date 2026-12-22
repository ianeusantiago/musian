import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../project/document.dart';

/// Strip sizes of the Mixer.
enum MixerLayout {
  compact('Compacto'),
  wide('Largo'),
  extra('Extra grande');

  const MixerLayout(this.label);
  final String label;
}

/// How the Mixer is shown. Saved in the project's optional view section (it
/// marks the project as changed, but is not an undo step: nothing sounds
/// different).
@immutable
class MixerViewState {
  const MixerViewState({this.layout = MixerLayout.wide, this.wave = false});
  final MixerLayout layout;

  /// Meters show the recent waveform instead of the peak (Alt+W).
  final bool wave;

  MixerViewState copyWith({MixerLayout? layout, bool? wave}) =>
      MixerViewState(layout: layout ?? this.layout, wave: wave ?? this.wave);

  /// Null while everything is at its default.
  Map<String, Object?>? toJson() => this == const MixerViewState()
      ? null
      : {if (layout != MixerLayout.wide) 'layout': layout.name, if (wave) 'wave': true};

  /// Unknown or wrong values read as the defaults.
  static MixerViewState fromJson(Object? m) => m is! Map
      ? const MixerViewState()
      : MixerViewState(
          layout: MixerLayout.values.where((l) => l.name == m['layout']).firstOrNull ?? MixerLayout.wide,
          wave: m['wave'] == true,
        );

  @override
  bool operator ==(Object other) => other is MixerViewState && other.layout == layout && other.wave == wave;

  @override
  int get hashCode => Object.hash(layout, wave);
}

class MixerViewNotifier extends Notifier<MixerViewState> {
  @override
  MixerViewState build() => const MixerViewState();

  void setLayout(MixerLayout l) => state = state.copyWith(layout: l);
  void toggleWave() => state = state.copyWith(wave: !state.wave);
  void reset() => state = const MixerViewState();
  void loadFrom(ProjectDocument doc) => state = MixerViewState.fromJson(doc.view['mixer']);
}

final mixerViewProvider = NotifierProvider<MixerViewNotifier, MixerViewState>(MixerViewNotifier.new);
