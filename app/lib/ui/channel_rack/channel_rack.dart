import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/automation.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../theme/musian_theme.dart';
import '../automation/curve_painter.dart';
import '../windows/window_manager.dart';
import 'channel_row.dart';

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
    final channels = ref.watch(channelRackProvider);
    final rack = ref.read(channelRackProvider.notifier);
    final sel = ref.watch(selectedChannelModelProvider)?.id;
    return DragTarget<String>(
      onAcceptWithDetails: (d) => _guard(() => rack.add(d.data)),
      builder: (context, candidates, _) => ColoredBox(
        key: const Key('channelRack'),
        color: candidates.isEmpty
            ? p.content
            : Color.lerp(p.content, p.accent, .08)!,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            for (var i = 0; i < channels.length; i++)
              ChannelRow(
                key: ValueKey(channels[i].id),
                index: i,
                channel: channels[i],
                selected: sel == channels[i].id,
                onSelect: () => ref
                    .read(selectedChannelProvider.notifier)
                    .select(channels[i].id),
              ),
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
                      onPressed: rack.addSynth,
                      child: const Text('Musian Synth'),
                    ),
                  ],
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => ref
                        .read(hintProvider.notifier)
                        .show('Clique: adicionar sample ou Musian Synth'),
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
