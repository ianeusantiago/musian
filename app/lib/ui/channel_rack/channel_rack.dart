import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/automation.dart';
import '../../state/browser_drag.dart';
import '../../state/channel_groups.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/instruments.dart';
import '../../state/plugin_catalog.dart';
import '../../theme/musian_theme.dart';
import '../automation/curve_painter.dart';
import '../browser/browser_tree.dart' show loadPreset;
import '../controls/typing.dart';
import '../windows/window_manager.dart';
import 'channel_row.dart';
import 'graph_editor.dart';
import 'rack_menus.dart';
import 'step_button.dart';

/// FL-style Channel Rack window body: one [ChannelRow] per channel plus a
/// "+" row that adds a channel from the audio picker. Audio files dragged
/// from the browser are dropped in as new channels.
class ChannelRackView extends ConsumerStatefulWidget {
  const ChannelRackView({super.key});

  @override
  ConsumerState<ChannelRackView> createState() => _ChannelRackViewState();
}

class _ChannelRackViewState extends ConsumerState<ChannelRackView> {
  final _addMenu = MenuController();
  final _focus = FocusNode(debugLabel: 'channelRack');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// Rack-only shortcuts (only while the rack has focus): Ctrl+K Graph
  /// Editor, Alt+C clone, Alt+Del delete, Alt+G group selected.
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || isTypingText) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final rack = ref.read(channelRackProvider.notifier);
    final ctrl = kb.isControlPressed && !kb.isAltPressed && !kb.isShiftPressed && !kb.isMetaPressed;
    final alt = kb.isAltPressed && !kb.isControlPressed && !kb.isShiftPressed && !kb.isMetaPressed;
    final k = e.logicalKey;
    if (ctrl && k == LogicalKeyboardKey.keyK) {
      ref.read(graphEditorProvider.notifier).toggle();
    } else if (alt && k == LogicalKeyboardKey.keyC) {
      rack.cloneTargets();
    } else if (alt && k == LogicalKeyboardKey.delete) {
      rack.removeTargets();
    } else if (alt && k == LogicalKeyboardKey.keyG) {
      rack.groupTargets();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _guard(Future<void> Function() f) async {
    try {
      await f();
    } on MusianLoadException {
      if (!mounted) return;
      ref
          .read(hintProvider.notifier)
          .show('Não foi possível abrir este arquivo');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final all = ref.watch(channelRackProvider);
    final filter = ref.watch(rackGroupFilterProvider);
    final channels = [for (final c in all) if (filter == null || c.group == filter) c];
    final rack = ref.read(channelRackProvider.notifier);
    final sel = ref.watch(selectedChannelModelProvider)?.id;
    final picked = {for (final x in ref.watch(rackSelectionProvider)) rack.resolve(x)};
    final audible = rack.audible();
    final graph = ref.watch(graphEditorProvider).open;
    return DragTarget<BrowserDrag>(
      onWillAcceptWithDetails: (d) => switch (d.data) {
        SampleDrag() => true,
        PluginDrag(:final plugin) => !plugin.isEffect,
        final PresetDrag x => x.kind == PresetKind.instrument,
      },
      onAcceptWithDetails: (d) => _guard(() async => switch (d.data) {
            SampleDrag(:final path) => await rack.addUndoable(path),
            PluginDrag(:final plugin) => await ref.read(pluginActionsProvider).add(plugin),
            PresetDrag(:final path) => await loadPreset(ref, path),
          }),
      builder: (context, candidates, _) => Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          if (!_focus.hasFocus && FocusManager.instance.primaryFocus?.context?.widget is! EditableText) {
            _focus.requestFocus();
          }
        },
        child: ColoredBox(
        key: const Key('channelRack'),
        color: candidates.isEmpty
            ? p.content
            : Color.lerp(p.content, p.accent, .08)!,
        // Rows and the Graph Editor share one horizontal scroll, so the bars
        // stay under their step pads in long patterns.
        child: LayoutBuilder(builder: (context, box) {
          var steps = 0;
          for (final c in channels) {
            if (c.steps.length > steps) steps = c.steps.length;
          }
          final need = kStepStripLeft + stepStripWidth(steps) + 24;
          final w = need > box.maxWidth ? need : box.maxWidth;
          return SingleChildScrollView(
            key: const Key('rackHScroll'),
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: w,
              height: box.maxHeight,
              child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
              child: Row(children: [
                const RackMenuButton(),
                const SizedBox(width: 6),
                const GroupFilterButton(),
              ]),
            ),
            for (var i = 0; i < channels.length; i++)
              ChannelRow(
                key: ValueKey(channels[i].id),
                index: i,
                channel: channels[i],
                selected: sel == channels[i].id,
                picked: picked.contains(channels[i].id),
                audible: audible.contains(channels[i].id),
                onSelect: () => ref
                    .read(selectedChannelProvider.notifier)
                    .select(channels[i].id),
              ),
            if (graph) const GraphEditor(),
            // Automation clips have rows too, without steps (FL).
            for (final (i, a) in ref.watch(automationsProvider).indexed)
              _AutomationRow(key: ValueKey('auto${a.id}'), index: i, automation: a),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: MenuAnchor(
                  controller: _addMenu,
                  menuChildren: [
                    MenuItemButton(
                      onPressed: () => _guard(() async {
                        await rack.addFromPicker();
                      }),
                      child: const Text('Sample de áudio…'),
                    ),
                    MenuItemButton(
                      onPressed: rack.addSynthUndoable,
                      child: const Text('Musian Synth'),
                    ),
                    for (final s in kInstruments)
                      MenuItemButton(onPressed: () => s.add(rack), child: Text(s.name)),
                  ],
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => ref
                        .read(hintProvider.notifier)
                        .show('Clique: adicionar sample ou instrumento'),
                    onExit: (_) => ref.read(hintProvider.notifier).clear(),
                    child: GestureDetector(
                      key: const Key('addChannel'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () =>
                          _addMenu.isOpen ? _addMenu.close() : _addMenu.open(),
                      child: Container(
                        height: 20,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          border: Border.all(color: p.gridLine),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '+',
                              style: TextStyle(fontSize: 13, color: p.accent),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Adicionar canal…',
                              style: TextStyle(
                                fontSize: 11,
                                color: p.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
            ),
          );
        }),
      ),
      ),
      ),
    );
  }
}

class _AutomationRow extends ConsumerWidget {
  const _AutomationRow({super.key, required this.index, required this.automation});
  final int index;
  final AutomationModel automation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final a = automation;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => ref.read(hintProvider.notifier).show('Clique: editar a automação ${a.name}'),
      onExit: (_) => ref.read(hintProvider.notifier).clear(),
      child: GestureDetector(
        key: Key('autoRow$index'),
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(windowManagerProvider.notifier).openAutomation(a.id),
        child: Container(
          height: 24,
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: p.clipLilac.withValues(alpha: .25),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(children: [
            SizedBox(
              width: 150,
              child: Text(a.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.text)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: CustomPaint(
                  painter: CurvePainter(
                      points: a.points, from: 0, to: a.length.toDouble(), color: p.accent),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
