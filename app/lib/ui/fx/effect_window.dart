import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';
import '../windows/window_manager.dart';
import 'fx_knob.dart';
import 'param_eq_view.dart';
import 'visualizer_panel.dart';

/// (insert, slot) shown by the effect window, or null.
final effectWindowTargetProvider = Provider<(int, int)?>((ref) {
  final list = ref.watch(windowManagerProvider);
  for (final w in list) {
    if (w.kind == WindowKind.effect) return w.fx;
  }
  return null;
});

/// "Reverb — Insert 2".
String effectWindowTitle(WidgetRef ref) {
  final t = ref.watch(effectWindowTargetProvider);
  if (t == null) return 'Efeito';
  final m = ref.watch(mixerProvider)[t.$1];
  final s = m.slots[t.$2];
  return '${s.isEmpty ? 'Vazio' : s.displayName} — ${m.name}';
}

/// Plugin window body: one purple knob per parameter (value in units
/// under it) plus the slot mix. A drag is one undo step, recorded on mouse-up.
class EffectWindowBody extends ConsumerStatefulWidget {
  const EffectWindowBody({super.key});

  @override
  ConsumerState<EffectWindowBody> createState() => _EffectWindowBodyState();
}

class _EffectWindowBodyState extends ConsumerState<EffectWindowBody> {
  Mixer get _mx => ref.read(mixerProvider.notifier);

  /// A knob with its label and value in units.
  Widget _cell(MusianPalette p, Widget knob, Key valueKey, String label, String value, {double width = 72}) =>
      SizedBox(
        width: width,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          knob,
          const SizedBox(height: 4),
          Text(label.toUpperCase(),
              style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 2),
          Text(value,
              key: valueKey, style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
        ]),
      );

  /// A knob shows its note itself (FxParamKnob).
  Widget _noted(String? note, Widget child) => note == null
      ? child
      : MouseRegion(
          onEnter: (_) => ref.read(hintProvider.notifier).show(note),
          onExit: (_) => ref.read(hintProvider.notifier).clear(),
          child: child,
        );

  Widget _param(MusianPalette p, int i, int k, int n, FxParamSpec spec, double v) => spec.toggle
      ? _noted(
          spec.note,
          AutomationMenu(
            target: AutoTarget(kAutoFxParam, i, k, n),
            name: automationName(spec.fullName, ref.read(mixerProvider)[i].slots[k].displayName),
            norm: v,
            builder: (_, automated, live) => _switch(p, i, k, n, spec, v, live: live, automated: automated),
          ))
      : _cell(p, FxParamKnob(insert: i, slot: k, param: n), Key('fxParamValue$n'), spec.name, spec.format(v));

  Widget _mix(MusianPalette p, int i, int k, double mix, {double size = 34, double width = 72}) => _cell(
      p,
      FxParamKnob(insert: i, slot: k, param: kFxMixParam, size: size),
      const Key('fxWinMixValue'),
      kFxMixSpec.name,
      kFxMixSpec.format(mix),
      width: width);

  /// Framed section with its caption ("Graves").
  Widget _group(MusianPalette p, String name, List<Widget> cells) => Container(
        key: Key('fxGroup$name'),
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
        decoration: BoxDecoration(
          color: p.contentAlt,
          border: Border.all(color: p.gridLine),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(name, style: TextStyle(fontSize: 10, color: p.textMuted)),
          ),
          Wrap(spacing: 4, runSpacing: 12, children: cells),
        ]),
      );

  /// Off/on parameter: click flips 0 ↔ 1 (one undo step).
  Widget _switch(MusianPalette p, int i, int k, int n, FxParamSpec spec, double v,
      {double? live, bool automated = false}) {
    final shown = live ?? v, on = shown >= 0.5;
    return SizedBox(
      width: 72,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: Key('fxSwitch$n'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_mx.applyFxParam(i, k, n, v >= 0.5 ? 0 : 1)) _mx.commitFxParam(i, k, n, v);
            },
            child: Stack(clipBehavior: Clip.none, children: [Container(
              width: 34,
              height: 18,
              padding: const EdgeInsets.all(2),
              alignment: on ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: on ? p.accent : p.contentAlt,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: p.gridLine),
              ),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on ? Colors.white : p.textMuted,
                ),
              ),
            ),
              if (automated) const Positioned(right: -2, top: -2, child: AutomatedMark()),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Text(spec.name.toUpperCase(),
            style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
        const SizedBox(height: 2),
        Text(spec.format(shown),
            key: Key('fxParamValue$n'), style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final t = ref.watch(effectWindowTargetProvider);
    if (t == null) return const SizedBox.shrink();
    final (i, k) = t;
    final s = ref.watch(mixerProvider)[i].slots[k];
    final spec = s.spec;
    if (spec == null) {
      return Center(child: Text('Slot vazio', style: TextStyle(fontSize: 11, color: p.textMuted)));
    }
    if (spec.id == kVisualizerType) return VisualizerPanel(insert: i, slot: k);
    final Widget body;
    if (spec.id == 7) {
      body = ParamEqView(insert: i, slot: k, mix: _mix(p, i, k, s.mix, size: 26, width: 48));
    } else {
      // Consecutive parameters of one group share a frame.
      final children = <Widget>[];
      for (var n = 0; n < spec.params.length;) {
        final group = spec.params[n].group;
        final cells = <Widget>[];
        do {
          cells.add(_param(p, i, k, n, spec.params[n], s.params[n]));
          n++;
        } while (n < spec.params.length && group != null && spec.params[n].group == group);
        children.addAll(group == null ? cells : [_group(p, group, cells)]);
      }
      final grouped = spec.params.first.group != null;
      body = Wrap(spacing: grouped ? 8 : 4, runSpacing: grouped ? 8 : 12, children: [
        ...children,
        // Level with the knobs inside the frames.
        Padding(padding: EdgeInsets.only(top: grouped ? 27 : 0), child: _mix(p, i, k, s.mix)),
      ]);
    }
    return Container(
        color: p.panel, padding: const EdgeInsets.all(12), alignment: Alignment.topLeft, child: body);
  }
}
