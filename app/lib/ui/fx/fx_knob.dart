import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';

/// Purple knob of one effect parameter, or of the slot's mix ([kFxMixParam]): a
/// drag, a run of wheel notches and a double-click are one undo step each;
/// right-click offers the automation clip (not for the mix).
class FxParamKnob extends ConsumerStatefulWidget {
  const FxParamKnob(
      {super.key, required this.insert, required this.slot, required this.param, this.size = 34, this.knobKey});
  final int insert, slot, param;
  final double size;

  /// Key of the inner knob; null = the effect window's.
  final Key? knobKey;

  @override
  ConsumerState<FxParamKnob> createState() => _FxParamKnobState();
}

class _FxParamKnobState extends ConsumerState<FxParamKnob> {
  FxDrag? _drag; // while the mouse button is down
  bool _pressed = false; // no wheel notch since the last mouse-down
  bool _join = false; // the next wheel notch extends the last one

  Mixer get _mx => ref.read(mixerProvider.notifier);

  @override
  void didUpdateWidget(FxParamKnob old) {
    super.didUpdateWidget(old);
    if (old.insert != widget.insert || old.slot != widget.slot || old.param != widget.param) {
      _drag?.endLater(); // kept until the release, so later moves do nothing
      _join = false;
    }
  }

  @override
  void dispose() {
    _drag?.endLater();
    _drag = null;
    super.dispose();
  }

  void _down() {
    _drag = _mx.beginFxDrag(widget.insert, widget.slot);
    _pressed = true;
    _join = false;
  }

  void _up() {
    _drag?.end();
    _drag = null;
  }

  void _change(double v, double defaultValue) {
    if (!mounted) return; // the pointer outlives a closed window
    final drag = _drag;
    if (drag != null) return drag.set(widget.param, v);
    // Without a drag: a wheel notch, or the double-click reset.
    final reset = _pressed && v == defaultValue;
    _mx.nudgeFxParam(widget.insert, widget.slot, widget.param, v, join: _join);
    _join = !reset;
    _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final (i, k, n) = (widget.insert, widget.slot, widget.param);
    final s = ref.watch(mixerProvider.select((m) => m[i].slots[k]));
    final isMix = n == kFxMixParam;
    if (s.isEmpty || (!isMix && n >= s.params.length)) return SizedBox.square(dimension: widget.size);
    final ps = isMix ? kFxMixSpec : s.spec!.params[n];
    final v = isMix ? s.mix : s.params[n];
    Widget knob(bool automated, double? live) => Knob(
          key: widget.knobKey ?? Key(isMix ? 'fxWinMix' : 'fxParam$n'),
          value: live ?? v,
          defaultValue: ps.defaultValue,
          color: KnobColor.purple,
          size: widget.size,
          automated: automated,
          onChanged: (x) => _change(x, ps.defaultValue),
        );
    return MouseRegion(
      onEnter: (_) => ref.read(hintProvider.notifier).show([
            '${ps.fullName}: ${ps.format(v)}',
            ?ps.note,
            'Duplo clique: padrão',
            if (!isMix) 'Botão direito: automação',
          ].join('  |  ')),
      onExit: (_) {
        _join = false;
        ref.read(hintProvider.notifier).clear();
      },
      child: Listener(
        onPointerDown: (_) => _down(),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        child: isMix
            ? knob(false, null)
            : AutomationMenu(
                target: AutoTarget(kAutoFxParam, i, k, n),
                name: automationName(ps.fullName, s.displayName),
                norm: v,
                builder: (context, automated, live) => knob(automated, live),
              ),
      ),
    );
  }
}
