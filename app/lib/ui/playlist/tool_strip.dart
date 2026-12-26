import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/playlist_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

const double kToolStripHeight = 28;

const kSnapLabels = <Snap, String>{
  Snap.none: 'Nenhum',
  Snap.step: 'Passo',
  Snap.beat: 'Tempo',
  Snap.bar: 'Compasso',
};

/// FL-order tool buttons plus the snap menu.
class ToolStrip extends ConsumerWidget {
  const ToolStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final view = ref.watch(playlistViewProvider);
    final n = ref.read(playlistViewProvider.notifier);
    Widget tool(String id, IconData icon, String hint, PlaylistTool? t) => ToolButton(
      key: Key('tool-$id'),
      icon: icon,
      hint: hint,
      active: t != null && view.tool == t,
      onTap: t == null ? null : () => n.setTool(t),
    );
    return Container(
      height: kToolStripHeight,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: p.panel,
      // Scrolls where it does not fit: a narrow window, a large interface.
      child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(
        children: [
          tool('draw', Icons.edit, 'Desenhar (P)', PlaylistTool.draw),
          tool('paint', Icons.brush, 'Pintar (B): arraste para repetir clipes', PlaylistTool.paint),
          tool('delete', Icons.delete_outline, 'Apagar (D)', PlaylistTool.delete),
          tool('mute', Icons.volume_off, 'Silenciar (T)', PlaylistTool.mute),
          tool('slice', Icons.content_cut, 'Cortar (C)', PlaylistTool.slice),
          tool('select', Icons.near_me, 'Selecionar (E)', PlaylistTool.select),
          tool('slip', Icons.swap_horiz, 'Slip (S): arraste o conteúdo dentro do clipe', PlaylistTool.slip),
          tool('zoom', Icons.zoom_in, 'Zoom (em breve)', null),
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
                key: const Key('snapMenu'),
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
        ],
      )),
    );
  }
}

/// Toolbar icon button (accent fill when active); hint on hover.
class ToolButton extends ConsumerWidget {
  const ToolButton({
    super.key,
    required this.icon,
    required this.hint,
    required this.active,
    required this.onTap,
  });
  final IconData icon;
  final String hint;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final enabled = onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => ref.read(hintProvider.notifier).tip(hint),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 24,
          height: 22,
          margin: const EdgeInsets.only(right: 2),
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Icon(
            icon,
            size: 15,
            color: active ? const Color(0xFFFFFFFF) : (enabled ? p.text : p.textMuted.withValues(alpha: .5)),
          ),
        ),
      ),
    );
  }
}
