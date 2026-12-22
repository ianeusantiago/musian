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
  double? _from;

  Mixer get _mx => ref.read(mixerProvider.notifier);

  Widget _cell(MusianPalette p, Key key, Key valueKey, String label, String value, double v,
          double def, ValueChanged<double> live, VoidCallback down, VoidCallback up,
          {AutoTarget? auto, String? autoName}) =>
      SizedBox(
        width: 72,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Listener(
            onPointerDown: (_) => down(),
            onPointerUp: (_) => up(),
            child: auto == null
                ? Knob(key: key, value: v, defaultValue: def, color: KnobColor.purple, size: 34, onChanged: live)
                : AutomationMenu(
                    target: auto,
                    name: autoName!,
                    norm: v,
                    builder: (context, automated, l) => Knob(
                      key: key,
                      value: l ?? v,
                      defaultValue: def,
                      color: KnobColor.purple,
                      size: 34,
                      automated: automated,
                      onChanged: live,
                    ),
                  ),
          ),
          const SizedBox(height: 4),
          Text(label.toUpperCase(),
              style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 2),
          Text(value,
              key: valueKey, style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
        ]),
      );

  Widget _hinted(String? hint, Widget child) => hint == null
      ? child
      : MouseRegion(
          onEnter: (_) => ref.read(hintProvider.notifier).show(hint),
          onExit: (_) => ref.read(hintProvider.notifier).clear(),
          child: child,
        );

  /// Off/on parameter: click flips 0 ↔ 1 (one undo step).
  Widget _switch(MusianPalette p, int i, int k, int n, FxParamSpec spec, double v) {
    final on = v >= 0.5;
    return SizedBox(
      width: 72,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: Key('fxSwitch$n'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_mx.applyFxParam(i, k, n, on ? 0 : 1)) _mx.commitFxParam(i, k, n, v);
            },
            child: Container(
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
          ),
        ),
        const SizedBox(height: 12),
        Text(spec.name.toUpperCase(),
            style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
        const SizedBox(height: 2),
        Text(spec.format(v),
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
    return Container(
      color: p.panel,
      padding: const EdgeInsets.all(12),
      alignment: Alignment.topLeft,
      child: Wrap(spacing: 4, runSpacing: 12, children: [
        for (var n = 0; n < spec.params.length; n++)
          if (spec.params[n].toggle)
            _hinted(spec.params[n].hint, _switch(p, i, k, n, spec.params[n], s.params[n]))
          else
          _hinted(spec.params[n].hint, _cell(
            p,
            Key('fxParam$n'),
            Key('fxParamValue$n'),
            spec.params[n].name,
            spec.params[n].format(s.params[n]),
            s.params[n],
            spec.params[n].defaultValue,
            (v) => _mx.applyFxParam(i, k, n, v),
            () => _from = s.params[n],
            () {
              final from = _from;
              _from = null;
              if (from != null) _mx.commitFxParam(i, k, n, from);
            },
            auto: AutoTarget(kAutoFxParam, i, k, n),
            autoName: automationName(spec.params[n].name, s.displayName),
          )),
        _cell(p, const Key('fxWinMix'), const Key('fxWinMixValue'), 'Mix', formatPct(s.mix), s.mix, 1,
            (v) => _mx.applyFxMix(i, k, v), () => _from = s.mix, () {
          final from = _from;
          _from = null;
          if (from != null) _mx.commitFxMix(i, k, from);
        }),
      ]),
    );
  }
}
