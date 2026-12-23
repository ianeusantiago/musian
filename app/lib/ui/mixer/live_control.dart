import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/mixer.dart';

/// Connects a knob or fader to a [LiveParam]: a drag, a run of wheel notches
/// and a double-click are one undo step each. A drag whose control goes away
/// (window closed, strip scrolled off) is recorded as far as it got.
class LiveControl<T> extends ConsumerStatefulWidget {
  const LiveControl({super.key, required this.param, required this.builder, this.resetValue});
  final LiveParam<T> param;

  /// What a double-click sets.
  final T? resetValue;
  final Widget Function(BuildContext context, ValueChanged<T> onChanged) builder;

  @override
  ConsumerState<LiveControl<T>> createState() => _LiveControlState<T>();
}

class _LiveControlState<T> extends ConsumerState<LiveControl<T>> {
  LiveDrag<T>? _drag; // while the mouse button is down
  bool _pressed = false; // no wheel notch since the last mouse-down
  bool _join = false; // the next wheel notch extends the last one

  Mixer get _mx => ref.read(mixerProvider.notifier);

  @override
  void didUpdateWidget(LiveControl<T> old) {
    super.didUpdateWidget(old);
    if (old.param.id != widget.param.id) {
      _drag?.endLater(); // kept until the release, so later moves do nothing
      _join = false;
    }
  }

  @override
  void dispose() {
    _drag?.endLater();
    super.dispose();
  }

  void _up() {
    _drag?.end();
    _drag = null;
  }

  void _change(T v) {
    if (!mounted) return; // the pointer outlives the control
    final drag = _drag;
    if (drag != null) return drag.set(v);
    final reset = _pressed && v == widget.resetValue;
    _mx.nudge(widget.param, v, join: _join);
    _join = !reset;
    _pressed = false;
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
        opaque: false,
        onExit: (_) => _join = false,
        child: Listener(
          onPointerDown: (_) {
            if (!mounted) return;
            _drag = _mx.beginDrag(widget.param);
            _pressed = true;
            _join = false;
          },
          onPointerUp: (_) => _up(),
          onPointerCancel: (_) => _up(),
          child: widget.builder(context, _change),
        ),
      );
}
