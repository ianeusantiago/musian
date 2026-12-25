import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/last_touched.dart';
import '../../state/project_state.dart';

export '../../state/automation.dart' show automationName;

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

  @override
  void didUpdateWidget(AutomationMenu old) {
    super.didUpdateWidget(old);
    if (old.norm != widget.norm) ref.read(lastTouchedProvider.notifier).follow(widget.target, widget.norm);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.target;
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
      ],
      child: GestureDetector(
        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons == kPrimaryButton) _touch();
          },
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) _touch();
          },
          child: widget.builder(context, automated, live),
        ),
      ),
    );
  }
}
