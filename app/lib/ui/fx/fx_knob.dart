import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';

/// Purple knob of one effect parameter: a drag, a run of wheel notches and a
/// double-click are one undo step each; right-click offers the automation clip.
class FxParamKnob extends ConsumerStatefulWidget {
  const FxParamKnob({super.key, required this.insert, required this.slot, required this.param, this.size = 34});
  final int insert, slot, param;
  final double size;

  @override
  ConsumerState<FxParamKnob> createState() => _FxParamKnobState();
}

class _FxParamKnobState extends ConsumerState<FxParamKnob> {
  double? _from; // value at mouse-down while dragging
  bool _join = false; // the next wheel notch extends the last one

  Mixer get _mx => ref.read(mixerProvider.notifier);

  @override
  void didUpdateWidget(FxParamKnob old) {
    super.didUpdateWidget(old);
    if (old.insert != widget.insert || old.slot != widget.slot || old.param != widget.param) {
      _from = null;
      _join = false;
    }
  }

  void _change(double v) {
    final (i, k, n) = (widget.insert, widget.slot, widget.param);
    if (_from != null) {
      _mx.applyFxParam(i, k, n, v);
    } else {
      _mx.nudgeFxParam(i, k, n, v, join: _join);
      _join = true;
    }
  }

  void _release() {
    final from = _from;
    _from = null;
    if (from != null) _mx.commitFxParam(widget.insert, widget.slot, widget.param, from);
  }

  @override
  Widget build(BuildContext context) {
    final (i, k, n) = (widget.insert, widget.slot, widget.param);
    final s = ref.watch(mixerProvider.select((m) => m[i].slots[k]));
    final spec = s.spec;
    if (spec == null || n >= s.params.length) return SizedBox.square(dimension: widget.size);
    final ps = spec.params[n];
    final v = s.params[n];
    return MouseRegion(
      onEnter: (_) => ref.read(hintProvider.notifier).show([
            '${ps.fullName}: ${ps.format(v)}',
            ?ps.note,
            'Duplo clique: padrão',
            'Botão direito: automação',
          ].join('  |  ')),
      onExit: (_) {
        _join = false;
        ref.read(hintProvider.notifier).clear();
      },
      child: Listener(
        onPointerDown: (_) {
          _from = v;
          _join = false;
        },
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: AutomationMenu(
          target: AutoTarget(kAutoFxParam, i, k, n),
          name: automationName(ps.fullName, s.displayName),
          norm: v,
          builder: (context, automated, live) => Knob(
            key: Key('fxParam$n'),
            value: live ?? v,
            defaultValue: ps.defaultValue,
            color: KnobColor.purple,
            size: widget.size,
            automated: automated,
            onChanged: _change,
          ),
        ),
      ),
    );
  }
}
