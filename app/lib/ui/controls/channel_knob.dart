import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../automation/automation_menu.dart';
import 'knob.dart';

/// Turns pointer gestures on a control of [param] into undo steps: a drag, a
/// run of wheel notches and a double-click are one each, however they end.
class ChannelParamGesture extends ConsumerStatefulWidget {
  const ChannelParamGesture(this.channel, this.param, {super.key, required this.builder});
  final ChannelModel channel;
  final ChannelParam param;

  /// Gets the value to show: while dragging, where the pointer is (not rounded
  /// or limited by other settings). [change] sets it; [moveBy] adds to it.
  final Widget Function(
          BuildContext context, double value, ValueChanged<double> change, ValueChanged<double> moveBy)
      builder;

  @override
  ConsumerState<ChannelParamGesture> createState() => _ChannelParamGestureState();
}

class _ChannelParamGestureState extends ConsumerState<ChannelParamGesture> {
  ChannelKnobDrag? _drag; // while the mouse button is down
  double? _live; // of the drag
  bool _pressed = false; // no wheel notch since the last mouse-down
  bool _join = false; // the next wheel notch extends the last one

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  double get _value => widget.param.of(widget.channel)!;

  @override
  void didUpdateWidget(ChannelParamGesture old) {
    super.didUpdateWidget(old);
    if (old.channel.id != widget.channel.id || old.param != widget.param) {
      _drag?.endLater(); // kept until the release, so later moves do nothing
      _live = null;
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
    _drag = _rack.beginKnobDrag(widget.channel.id, widget.param);
    _live = null;
    _pressed = true;
    _join = false;
  }

  void _up() {
    _drag?.end();
    _drag = null;
    _live = null;
    if (mounted) setState(() {});
  }

  void _change(double v) {
    if (!mounted) return; // the pointer outlives a closed window
    if (_drag case final drag?) {
      if (!drag.active || drag.channel != widget.channel.id || drag.param != widget.param) return;
      setState(() => _live = v);
      return drag.set(v);
    }
    // Without a drag: a wheel notch, or the double-click reset.
    final reset = _pressed && v == widget.param.rangeIn(widget.channel).initial;
    _rack.nudgeKnob(widget.channel.id, widget.param, v, join: _join);
    _join = !reset;
    _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final live = _drag?.active ?? false ? _live : null;
    return MouseRegion(
      onExit: (_) => _join = false,
      child: Listener(
        onPointerDown: (_) => _down(),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        child: widget.builder(context, live ?? _value, _change, (d) => _change((_live ?? _value) + d)),
      ),
    );
  }
}

/// Knob of any [ChannelParam]; right-click offers the automation clip where the
/// setting has one.
class ChannelKnob extends StatelessWidget {
  const ChannelKnob(this.channel, this.param,
      {super.key, required this.knobKey, this.size = 18, this.color = KnobColor.white});
  final ChannelModel channel;
  final ChannelParam param;
  final Key knobKey;
  final double size;
  final KnobColor color;

  @override
  Widget build(BuildContext context) {
    final r = param.rangeIn(channel), auto = param.automationIn(channel);
    final span = r.max - r.min;
    return ChannelParamGesture(
      channel,
      param,
      builder: (context, v, change, _) {
        Widget knob(bool automated, double? live) => Knob(
              key: knobKey,
              value: live == null ? v : r.min + live * span,
              min: r.min,
              max: r.max,
              defaultValue: r.initial,
              color: color,
              size: size,
              automated: automated,
              onChanged: change,
            );
        if (auto == null) return knob(false, null);
        return AutomationMenu(
          target: auto.$1,
          name: automationName(auto.$2, channel.name),
          norm: (param.of(channel)! - r.min) / span,
          builder: (context, automated, live) => knob(automated, live),
        );
      },
    );
  }
}
