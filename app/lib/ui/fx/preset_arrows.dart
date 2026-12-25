import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/instrument_presets.dart';
import '../../state/mixer.dart';
import '../../state/preset_store.dart';
import '../../theme/musian_theme.dart';
import '../instruments/instrument_window.dart';
import '../synth/synth_window.dart';
import 'effect_window.dart';

/// One preset the arrows stop at.
typedef PresetStep = ({String id, String name, bool Function() isNow, FutureOr<bool> Function() load});

/// ‹ › in a window's header: the previous / next preset of what it shows, from
/// the one last chosen here while the values are still its own, or else the
/// first its values match. One that does not open is gone past. Each is one
/// undo step.
class PresetArrows extends ConsumerStatefulWidget {
  const PresetArrows(
      {super.key, required this.keyPrefix, required this.target, required this.steps, required this.none});
  final String keyPrefix;

  /// What the window shows; null = nothing.
  final Object? Function(WidgetRef ref) target;
  final Future<List<PresetStep>> Function(WidgetRef ref) steps;

  /// Said when there is no preset.
  final String none;

  @override
  ConsumerState<PresetArrows> createState() => _PresetArrowsState();
}

class _PresetArrowsState extends ConsumerState<PresetArrows> {
  bool _busy = false;
  (Object, String)? _last;

  /// What did not open, tried from preset [from] of [target].
  ({Object target, String? from, String id})? _failed;

  Future<void> _step(int dir) async {
    final t = widget.target(ref);
    if (_busy || t == null) return;
    _busy = true;
    try {
      final found = await widget.steps(ref);
      if (!mounted || widget.target(ref) != t) return;
      final hint = ref.read(hintProvider.notifier);
      if (found.isEmpty) return hint.show(widget.none);
      var at = _last?.$1 == t ? found.indexWhere((x) => x.id == _last!.$2 && x.isNow()) : -1;
      if (at < 0) at = found.indexWhere((x) => x.isNow());
      final n = found.length, from = at < 0 ? null : found[at].id;
      if (_failed case final f? when f.target == t && f.from == from) {
        final past = found.indexWhere((x) => x.id == f.id);
        if (past >= 0) at = past;
      }
      final next = found[at < 0 ? (dir > 0 ? 0 : n - 1) : (at + dir) % n];
      final same = next.isNow(); // another with the same values: nothing to load
      final ok = same || await next.load();
      if (ok) _last = (t, next.id);
      _failed = ok ? null : (target: t, from: from, id: next.id);
      hint.show(ok ? 'Preset: ${next.name}' : 'Não foi possível usar este preset');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    Widget arrow(Key key, IconData icon, String hint, int dir) => MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => ref.read(hintProvider.notifier).show(hint),
          onExit: (_) => ref.read(hintProvider.notifier).clear(),
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: () => _step(dir),
            child: SizedBox(width: 18, height: 20, child: Icon(icon, size: 14, color: p.text)),
          ),
        );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      arrow(Key('${widget.keyPrefix}Prev'), Icons.chevron_left, 'Preset anterior', -1),
      arrow(Key('${widget.keyPrefix}Next'), Icons.chevron_right, 'Próximo preset', 1),
      const SizedBox(width: 6),
    ]);
  }
}

/// The saved presets of the effect in the effect window.
class EffectPresetArrows extends StatelessWidget {
  const EffectPresetArrows({super.key});

  static Object? _target(WidgetRef ref) {
    final t = ref.read(effectWindowTargetProvider);
    if (t == null) return null;
    final type = ref.read(mixerProvider)[t.$1].slots[t.$2].type;
    return type == 0 ? null : (t, type);
  }

  static Future<List<PresetStep>> _steps(WidgetRef ref) async {
    final ((i, k), type) = _target(ref)! as ((int, int), int);
    final mixer = ref.read(mixerProvider.notifier);
    FxState now() => ref.read(mixerProvider)[i].slots[k].state;
    return [
      for (final x in await ref.read(presetStoreProvider).list(PresetKind.effect, fxPresetType(type)))
        if (fxStateOf(x, type) case final s?)
          (
            id: x.path,
            name: x.name,
            isNow: () => now() == s,
            load: () => mixer.loadFxState(i, k, type, s),
          ),
    ];
  }

  @override
  Widget build(BuildContext context) => const PresetArrows(
      keyPrefix: 'fxPreset', target: _target, steps: _steps, none: 'Nenhum preset salvo para este efeito');
}

/// The factory and saved presets of the channel in the instrument window
/// ([synth]: in the Musian Synth's).
class InstrumentPresetArrows extends StatelessWidget {
  const InstrumentPresetArrows({super.key, this.synth = false});
  final bool synth;

  ChannelModel? _channel(WidgetRef ref) =>
      ref.read(synth ? synthWindowChannelProvider : instrumentWindowChannelProvider);

  Object? _target(WidgetRef ref) => switch (_channel(ref)) {
        final c? => (c.id, instrumentPresetType(c)),
        null => null,
      };

  Future<List<PresetStep>> _steps(WidgetRef ref) async {
    final c = _channel(ref)!;
    final store = ref.read(presetStoreProvider);
    final saved = await store.list(PresetKind.instrument, instrumentPresetType(c)!);
    if (!ref.context.mounted) return const [];
    final rack = ref.read(channelRackProvider.notifier);
    return [
      for (final x in instrumentPresetSteps(c, saved, sameSample: store.sameSample))
        (
          id: x.id,
          name: x.name,
          isNow: () => switch (rack.byId(c.id)) { final now? => x.isNow(now), null => false },
          load: () => x.load(rack, c.id),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => PresetArrows(
      keyPrefix: 'instPreset', target: _target, steps: _steps, none: 'Nenhum preset para este instrumento');
}
