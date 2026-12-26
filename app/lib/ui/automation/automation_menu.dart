import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/automation_recording.dart';
import '../../state/controller_links.dart';
import '../../state/last_touched.dart';
import '../../state/project_state.dart';

export '../../state/automation.dart' show automationName;

/// Menu rows that link the control of [target] to a MIDI controller.
List<Widget> controllerItems(WidgetRef ref, AutoTarget target, String name) {
  final links = ref.read(controllerLinksProvider.notifier);
  final link = ref.read(controllerLinksProvider).of(target);
  return [
    MenuItemButton(
      key: const Key('linkController'),
      onPressed: () => links.learn(target, name),
      child: const Text('Vincular a controlador…'),
    ),
    if (link != null)
      MenuItemButton(
        key: const Key('unlinkController'),
        onPressed: () => links.unlink(target),
        child: Text('Desvincular (controlador ${link.cc})'),
      ),
  ];
}

/// Wraps a knob/fader of [target]: right-click offers "Criar clipe de
/// automação" (flat clip at [norm], the control's current 0..1 value).
/// [builder] gets whether the target is automated and, while SONG plays, the
/// engine's live 0..1 value (null otherwise) to show instead of the model's.
class AutomationMenu extends ConsumerStatefulWidget {
  const AutomationMenu({
    super.key,
    required this.target,
    required this.name,
    required this.norm,
    required this.builder,
    this.items,
  });
  final AutoTarget target;
  final String name;
  final double norm;

  /// The whole menu, when the control has more to offer than the clip.
  final List<Widget>? items;
  final Widget Function(BuildContext context, bool automated, double? live) builder;

  @override
  ConsumerState<AutomationMenu> createState() => _AutomationMenuState();
}

class _AutomationMenuState extends ConsumerState<AutomationMenu> {
  final _menu = MenuController();

  void _touch() =>
      ref.read(lastTouchedProvider.notifier).touch(widget.target, widget.name, widget.norm);

  /// The user has the control: pressed, or its next change is still theirs (a
  /// wheel notch, the last move before the release).
  bool _pressed = false, _last = false;

  void _change() {
    _last = true;
    // Only what the next frame shows is of this.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _last = false)
      ..ensureVisualUpdate();
  }

  void _up() {
    _pressed = false;
    _change();
  }

  @override
  void didUpdateWidget(AutomationMenu old) {
    super.didUpdateWidget(old);
    if (old.norm != widget.norm) ref.read(lastTouchedProvider.notifier).follow(widget.target, widget.norm);
    if (old.target != widget.target) {
      _pressed = _last = false;
    } else if (old.norm != widget.norm && (_pressed || _last)) {
      ref.read(automationRecorderProvider).moved(widget.target, widget.name, old.norm, widget.norm, open: _pressed);
    }
    _last = false;
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.target;
    ref.watch(controllerLinksProvider.select((s) => s.of(t))); // for the menu
    final automated = ref.watch(automationsProvider.select((l) => l.any((a) => a.target == t)));
    double? live;
    if (automated) {
      final running = ref.watch(projectProvider.select((s) => s.isPlaying && s.songMode));
      if (running) {
        ref.watch(projectProvider.select((s) => s.positionFrames));
        final v = ref.read(engineProvider).automationValue(t.kind, t.a, t.b, t.c);
        if (v >= 0) live = v;
      }
    }
    return MenuAnchor(
      controller: _menu,
      menuChildren: widget.items ?? [
        MenuItemButton(
          onPressed: () =>
              ref.read(automationsProvider.notifier).createClip(t, widget.name, widget.norm),
          child: const Text('Criar clipe de automação'),
        ),
        ...controllerItems(ref, t, widget.name),
      ],
      child: GestureDetector(
        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
        child: Listener(
          onPointerDown: (e) {
            _pressed = true;
            if (e.buttons != kPrimaryButton) return;
            _touch();
            ref.read(controllerLinksProvider.notifier).touched(t, widget.name);
          },
          onPointerUp: (_) => _up(),
          onPointerCancel: (_) => _up(),
          onPointerSignal: (e) {
            _change();
            if (e is PointerScrollEvent) _touch();
          },
          child: widget.builder(context, automated, live),
        ),
      ),
    );
  }
}
