import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/music_theory.dart';
import '../../state/note_recording.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../state/shortcuts.dart';
import '../../state/step_edit.dart';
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
  NoteToolKind.glue: ('Juntar notas', LogicalKeyboardKey.keyG),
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
            key: const Key('prToolsStepEdit'),
            shortcut: shortcutOf('prStepEdit'),
            onPressed: ref.read(stepEditProvider.notifier).toggle,
            child: const Text('Passo a passo'),
          ),
          const _RecoverItems(),
        ],
      );
}

/// "Recuperar o que toquei": the last phrase, and a menu with those before it.
/// Built each time the menu opens.
class _RecoverItems extends ConsumerWidget {
  const _RecoverItems();

  static String _ago(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    return s < 60 ? 'há $s s' : 'há ${s ~/ 60} min';
  }

  static String _what(PlayedPhrase p) {
    final notes = p.count == 1 ? '1 nota' : '${p.count} notas';
    final range = p.lowest == p.highest ? noteName(p.lowest) : '${noteName(p.lowest)} a ${noteName(p.highest)}';
    return '$notes ($range)';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.read(noteRecordingProvider.notifier);
    final all = n.phrases;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        MenuItemButton(
          key: const Key('prRecover'),
          onPressed: () {
            if (!n.recover()) ref.read(hintProvider.notifier).show('Nada foi tocado nos últimos 5 minutos');
          },
          child: Text(all.isEmpty ? 'Recuperar o que toquei' : 'Recuperar o que toquei: ${_what(all.last)}'),
        ),
        if (all.length > 1)
          SubmenuButton(
            key: const Key('prRecoverEarlier'),
            menuChildren: [
              for (var i = all.length - 2; i >= 0; i--)
                MenuItemButton(
                  key: Key('prRecover-$i'),
                  onPressed: () => n.recover(all[i]),
                  child: Text('${_ago(all[i].time)}: ${_what(all[i])}'),
                ),
            ],
            child: const Text('Recuperar antes disso'),
          ),
      ],
    );
  }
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
