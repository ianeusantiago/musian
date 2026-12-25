import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/piano_roll_view.dart';
import '../../state/step_edit.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import '../playlist/tool_strip.dart' show ToolButton, kSnapLabels, kToolStripHeight;
import 'tools_menu.dart';

/// Piano Roll tools (FL order) plus the snap menu; same look as the playlist's.
class PianoToolStrip extends ConsumerWidget {
  const PianoToolStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final view = ref.watch(pianoRollViewProvider);
    final n = ref.read(pianoRollViewProvider.notifier);
    Widget tool(String id, IconData icon, String hint, PianoTool t) => ToolButton(
      key: Key('prTool-$id'),
      icon: icon,
      hint: hint,
      active: view.tool == t,
      onTap: () => n.setTool(t),
    );
    return Container(
      height: kToolStripHeight,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: p.panel,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
        children: [
          tool('draw', Icons.edit, 'Desenhar (P)', PianoTool.draw),
          tool('paint', Icons.brush, 'Pintar (B)', PianoTool.paint),
          tool('delete', Icons.delete_outline, 'Apagar (D)', PianoTool.delete),
          tool('mute', Icons.volume_off, 'Silenciar (T)', PianoTool.mute),
          tool('slice', Icons.content_cut, 'Cortar (C)', PianoTool.slice),
          tool('select', Icons.near_me, 'Selecionar (E)', PianoTool.select),
          const SizedBox(width: 6),
          ToolButton(
            key: const Key('prTool-slide'),
            icon: Icons.change_history,
            hint: 'Slide (S): novas notas deslizam a afinação das notas que soam (mesmo grupo de cor)',
            active: view.slideTool,
            onTap: n.toggleSlideTool,
          ),
          ToolButton(
            key: const Key('prTool-porta'),
            icon: Icons.trending_up,
            hint: 'Porta (O): novas notas deslizam a partir da nota anterior',
            active: view.portaTool,
            onTap: n.togglePortaTool,
          ),
          ToolButton(
            key: const Key('prStepEdit'),
            icon: Icons.input,
            hint: 'Passo a passo (Ctrl+E): cada nota ou acorde tocado entra no cursor',
            active: ref.watch(stepEditProvider.select((s) => s.on)),
            onTap: ref.read(stepEditProvider.notifier).toggle,
          ),
          const SizedBox(width: 10),
          MenuAnchor(
            menuChildren: [
              for (final s in Snap.values)
                MenuItemButton(
                  leadingIcon: MenuMark.radio(view.snap == s),
                  onPressed: () => n.setSnap(s),
                  child: Text(kSnapLabels[s]!),
                ),
            ],
            builder: (context, ctl, _) => MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const Key('prSnapMenu'),
                behavior: HitTestBehavior.opaque,
                onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
                child: Container(
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ctl.isOpen ? p.gridLine : Colors.transparent,
                    border: Border.all(color: p.gridLine),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'Snap: ${kSnapLabels[view.snap]} ▾',
                    style: TextStyle(fontSize: 11, color: p.text),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          const PianoToolsMenu(),
          const SizedBox(width: 4),
          const PianoScaleControls(),
        ],
      ),
      ),
    );
  }
}
