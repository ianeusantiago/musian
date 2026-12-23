import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_rack.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';

/// VOL, PAN or PITCH knob of a channel: a drag, a run of wheel notches and a
/// double-click are one undo step each; right-click offers the automation clip.
class ChannelKnob extends ConsumerStatefulWidget {
  const ChannelKnob(this.channel, this.param,
      {super.key, required this.knobKey, this.size = 18, this.color = KnobColor.white});
  final ChannelModel channel;
  final ChannelKnobParam param;
  final Key knobKey;
  final double size;
  final KnobColor color;

  @override
  ConsumerState<ChannelKnob> createState() => _ChannelKnobState();
}

class _ChannelKnobState extends ConsumerState<ChannelKnob> {
  ChannelKnobDrag? _drag; // while the mouse button is down
  bool _pressed = false; // no wheel notch since the last mouse-down
  bool _join = false; // the next wheel notch extends the last one

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);

  @override
  void didUpdateWidget(ChannelKnob old) {
    super.didUpdateWidget(old);
    if (old.channel.id != widget.channel.id || old.param != widget.param) {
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
    _drag = _rack.beginKnobDrag(widget.channel.id, widget.param);
    _pressed = true;
    _join = false;
  }

  void _up() {
    _drag?.end();
    _drag = null;
  }

  void _change(double v) {
    if (!mounted) return; // the pointer outlives a closed window
    final drag = _drag;
    if (drag != null) return drag.set(v);
    // Without a drag: a wheel notch, or the double-click reset.
    final reset = _pressed && v == widget.param.defaultValue;
    _rack.nudgeKnob(widget.channel.id, widget.param, v, join: _join);
    _join = !reset;
    _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.param, v = p.of(widget.channel);
    final (kind, name) = switch (p) {
      ChannelKnobParam.volume => (kAutoChannelVolume, 'Volume'),
      ChannelKnobParam.pan => (kAutoChannelPan, 'Pan'),
      ChannelKnobParam.pitch => (kAutoChannelPitch, 'Pitch'),
    };
    return MouseRegion(
      onExit: (_) => _join = false,
      child: Listener(
        onPointerDown: (_) => _down(),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        child: AutomationMenu(
          target: AutoTarget(kind, widget.channel.id),
          name: automationName(name, widget.channel.name),
          norm: (v - p.min) / (p.max - p.min),
          builder: (context, automated, live) => Knob(
            key: widget.knobKey,
            value: live == null ? v : p.min + live * (p.max - p.min),
            min: p.min,
            max: p.max,
            defaultValue: p.defaultValue,
            color: widget.color,
            size: widget.size,
            automated: automated,
            onChanged: _change,
          ),
        ),
      ),
    );
  }
}
