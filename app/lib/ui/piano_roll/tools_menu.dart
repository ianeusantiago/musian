import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/music_theory.dart';
import '../../state/note_recording.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import '../playlist/tool_strip.dart' show ToolButton;
import 'tool_dialogs.dart';

/// Compact header button that opens a [MenuAnchor] (desktop look).
class StripMenu extends StatelessWidget {
  const StripMenu({super.key, required this.label, required this.children});
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return MenuAnchor(
      menuChildren: children,
      builder: (context, ctl, _) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
          child: Container(
            height: 20,
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: ctl.isOpen ? p.gridLine : Colors.transparent,
              border: Border.all(color: p.gridLine),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text('$label ▾', style: TextStyle(fontSize: 11, color: p.text)),
          ),
        ),
      ),
    );
  }
}

const _quickLabels = {
  NoteToolKind.quantize: ('Quantizar rápido', LogicalKeyboardKey.keyQ),
  NoteToolKind.chop: ('Picotar rápido', LogicalKeyboardKey.keyU),
  NoteToolKind.glue: ('Colar notas', LogicalKeyboardKey.keyG),
  NoteToolKind.articulate: ('Legato rápido', LogicalKeyboardKey.keyL),
};

/// "Ferramentas" menu: every tool dialog plus the quick (Ctrl) actions.
class PianoToolsMenu extends ConsumerWidget {
  const PianoToolsMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => StripMenu(
        key: const Key('prToolsMenu'),
        label: 'Ferramentas',
        children: [
          for (final k in NoteToolKind.values.where((k) => k.hasDialog))
            MenuItemButton(
              key: Key('prToolsItem-${k.name}'),
              shortcut: SingleActivator(kToolAltKeys.entries.firstWhere((e) => e.value == k).key, alt: true),
              onPressed: () => ref.read(noteToolDialogProvider.notifier).open(k),
              child: Text('${k.label}…'),
            ),
          const Divider(height: 8),
          for (final e in _quickLabels.entries)
            MenuItemButton(
              key: Key(e.key == NoteToolKind.glue ? 'prToolsItem-glue' : 'prToolsQuick-${e.key.name}'),
              shortcut: SingleActivator(e.value.$2, control: true),
              onPressed: () => applyQuickTool(ref, e.key),
              child: Text(e.value.$1),
            ),
          const Divider(height: 8),
          MenuItemButton(
            key: const Key('prRecover'),
            onPressed: () {
              if (!ref.read(noteRecordingProvider.notifier).recover()) {
                ref.read(hintProvider.notifier).show('Nada foi tocado nos últimos 5 minutos');
              }
            },
            child: const Text('Recuperar o que toquei'),
          ),
        ],
      );
}

/// Snap to scale (root + scale), chord stamp and ghost notes controls.
class PianoScaleControls extends ConsumerWidget {
  const PianoScaleControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(pianoRollViewProvider);
    final n = ref.read(pianoRollViewProvider.notifier);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ToolButton(
          key: const Key('prScaleSnap'),
          icon: Icons.piano,
          hint: 'Ajustar à escala: notas novas/movidas e ↑/↓ ficam na escala',
          active: v.scaleSnap,
          onTap: () => n.setScaleSnap(!v.scaleSnap),
        ),
        StripMenu(
          key: const Key('prScaleMenu'),
          label: '${kPitchClassNames[v.scaleRoot]} ${v.scale.label}',
          children: [
            const MenuCaption('Tônica'),
            for (var r = 0; r < 12; r++)
              MenuItemButton(
                leadingIcon: MenuMark.radio(v.scaleRoot == r),
                closeOnActivate: false,
                onPressed: () => n.setScaleRoot(r),
                child: Text(kPitchClassNames[r]),
              ),
            const MenuCaption('Escala'),
            for (final s in Scale.values)
              MenuItemButton(
                leadingIcon: MenuMark.radio(v.scale == s),
                onPressed: () => n.setScale(s),
                child: Text(s.label),
              ),
          ],
        ),
        StripMenu(
          key: const Key('prChordMenu'),
          label: v.chord == null
              ? 'Acorde: —'
              : 'Acorde: ${v.chord!.label}${v.inversion > 0 ? ' inv${v.inversion}' : ''}',
          children: [
            MenuItemButton(
              leadingIcon: MenuMark.radio(v.chord == null),
              onPressed: () => n.setChord(null),
              child: const Text('Nenhum (nota única)'),
            ),
            for (final c in Chord.values)
              MenuItemButton(
                leadingIcon: MenuMark.radio(v.chord == c),
                onPressed: () => n.setChord(c),
                child: Text(c.label),
              ),
            const MenuCaption('Inversão'),
            for (var i = 0; i <= 3; i++)
              MenuItemButton(
                leadingIcon: MenuMark.radio(v.inversion == i),
                onPressed: () => n.setInversion(i),
                child: Text(i == 0 ? 'Fundamental' : '$iª inversão'),
              ),
          ],
        ),
        ToolButton(
          key: const Key('prGhosts'),
          icon: Icons.layers_outlined,
          hint: 'Notas fantasma (Alt+V): outros canais e padrões sobrepostos',
          active: v.ghosts,
          onTap: n.toggleGhosts,
        ),
      ],
    );
  }
}
