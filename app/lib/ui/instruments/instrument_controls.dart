import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';

/// Yellow of the volume curves and of the VOL knobs.
const kInstrumentVolColor = Color(0xFFE9B21C);

/// Wraps [child] with a hint and, for clickable things, the hand cursor.
class HintArea extends ConsumerWidget {
  const HintArea(this.hint, {super.key, this.click = true, required this.child});
  final String hint;
  final bool click;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MouseRegion(
        cursor: click ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => ref.read(hintProvider.notifier).show(hint),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: child,
      );
}

/// Glossy frame of one group of controls.
class InstrumentPanel extends StatelessWidget {
  const InstrumentPanel({super.key, this.title, required this.child});
  final String? title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(p.content, Colors.white, .12)!, p.content],
          stops: const [0, .35],
        ),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: p.gridLine),
      ),
      child: title == null
          ? child
          : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title!, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.accent)),
              const SizedBox(height: 6),
              child,
            ]),
    );
  }
}

Widget instrumentLabel(MusianPalette p, String s) => Text(s.toUpperCase(),
    maxLines: 1,
    softWrap: false,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: 8, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: p.text));

/// Small button of the instrument windows (menus, choices).
class InstrumentButton extends StatelessWidget {
  const InstrumentButton(this.label, {super.key, required this.hint, required this.onTap, this.on = false});
  final String label, hint;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return HintArea(
      hint,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 20,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? p.accent : p.contentAlt,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: p.gridLine),
          ),
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: on ? Colors.white : p.text)),
        ),
      ),
    );
  }
}

/// [InstrumentButton] that opens a menu.
class InstrumentMenu extends StatefulWidget {
  const InstrumentMenu(this.label, {super.key, required this.hint, required this.items});
  final String label, hint;
  final List<Widget> items;

  @override
  State<InstrumentMenu> createState() => _InstrumentMenuState();
}

class _InstrumentMenuState extends State<InstrumentMenu> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) => MenuAnchor(
        controller: _menu,
        style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(240, 320))),
        menuChildren: widget.items,
        child: InstrumentButton('${widget.label} ▾',
            hint: widget.hint, onTap: () => _menu.isOpen ? _menu.close() : _menu.open()),
      );
}

/// Knob of instrument param [param] with its name and value: a drag, a run of
/// wheel notches and a double-click are one undo step each; right-click offers
/// the automation clip.
class InstrumentKnob extends ConsumerStatefulWidget {
  const InstrumentKnob(this.channel, this.param,
      {super.key, this.color = KnobColor.purple, this.size = 30, this.width = 62, this.format});
  final int channel, param;
  final KnobColor color;
  final double size, width;

  /// Shows the value instead of the spec's own format.
  final String Function(double v)? format;

  @override
  ConsumerState<InstrumentKnob> createState() => _InstrumentKnobState();
}

class _InstrumentKnobState extends ConsumerState<InstrumentKnob> {
  InstrumentDrag? _drag; // while the mouse button is down
  bool _pressed = false; // no wheel notch since the last mouse-down
  bool _join = false; // the next wheel notch extends the last one

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);

  @override
  void didUpdateWidget(InstrumentKnob old) {
    super.didUpdateWidget(old);
    if (old.channel != widget.channel || old.param != widget.param) {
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
    _drag = _rack.beginInstrumentDrag(widget.channel);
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
    _rack.nudgeInstrumentParam(widget.channel, widget.param, v, join: _join);
    _join = !reset;
    _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final n = widget.param;
    final (v, name, spec) = ref.watch(channelRackProvider.select((l) {
      for (final c in l) {
        if (c.id == widget.channel) return (c.instrumentParams.elementAtOrNull(n), c.name, c.instrument);
      }
      return (null, '', null);
    }));
    if (v == null || spec == null) return SizedBox(width: widget.width);
    final ps = spec.params[n];
    final text = (widget.format ?? ps.format)(v);
    return SizedBox(
      width: widget.width,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        MouseRegion(
          onEnter: (_) => ref
              .read(hintProvider.notifier)
              .show('${ps.name}: $text  |  Shift: fino  |  Duplo clique: padrão  |  Botão direito: automação'),
          onExit: (_) {
            _join = false;
            ref.read(hintProvider.notifier).clear();
          },
          child: Listener(
            onPointerDown: (_) => _down(),
            onPointerUp: (_) => _up(),
            onPointerCancel: (_) => _up(),
            child: AutomationMenu(
              target: AutoTarget(kAutoInstrumentParam, widget.channel, n),
              name: automationName(ps.name, name),
              norm: v,
              builder: (context, automated, live) => Knob(
                key: Key('instParam$n'),
                value: live ?? v,
                defaultValue: ps.defaultValue,
                color: widget.color,
                size: widget.size,
                automated: automated,
                onChanged: (x) => _change(x, ps.defaultValue),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        instrumentLabel(p, ps.label ?? ps.name),
        const SizedBox(height: 2),
        Text(text,
            key: Key('instValue$n'), maxLines: 1, style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
      ]),
    );
  }
}

/// Off/on param: a click is one undo step.
class InstrumentSwitch extends ConsumerWidget {
  const InstrumentSwitch(this.channel, this.param, {super.key, required this.hint, this.width = 62});
  final ChannelModel channel;
  final int param;
  final String hint;
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final spec = channel.instrument!.params[param], v = channel.instrumentParams[param], on = v >= .5;
    return SizedBox(
      width: width,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        HintArea(
          hint,
          child: GestureDetector(
            key: Key('instSwitch$param'),
            behavior: HitTestBehavior.opaque,
            onTap: () =>
                ref.read(channelRackProvider.notifier).setInstrumentParam(channel.id, param, on ? 0 : 1),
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
                decoration: BoxDecoration(shape: BoxShape.circle, color: on ? Colors.white : p.textMuted),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        instrumentLabel(p, spec.label ?? spec.name),
        const SizedBox(height: 2),
        Text(spec.format(v),
            key: Key('instValue$param'), maxLines: 1, softWrap: false, style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
      ]),
    );
  }
}
