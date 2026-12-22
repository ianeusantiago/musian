import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/preset_store.dart';
import '../controls/desktop_menu.dart';
import 'delay_button.dart';
import 'insert_look_dialog.dart';
import 'preset_menu.dart';

/// Right-click menu of insert [m]'s strip.
List<Widget> insertMenuItems(BuildContext owner, WidgetRef ref, InsertModel m) {
  final mx = ref.read(mixerProvider.notifier);
  final i = m.index;
  return [
    MenuItemButton(
      key: const Key('insertLook'),
      shortcut: const SingleActivator(LogicalKeyboardKey.f2),
      onPressed: () => showInsertLookDialog(owner, ref, i),
      child: const Text('Nome, cor e ícone…'),
    ),
    MenuItemButton(onPressed: () => showDelayPrompt(owner, ref, i), child: const Text('Atraso da faixa…')),
    MenuItemButton(
        leadingIcon: MenuMark.check(m.locked), onPressed: () => mx.toggleLock(i), child: const Text('Travar mudo')),
    if (i != 0) ...[
      const MenuSeparator(),
      const MenuCaption('Posição'),
      for (final (d, name) in const [
        (InsertDock.left, 'Fixo à esquerda'),
        (InsertDock.centre, 'Centro (rola)'),
        (InsertDock.right, 'Fixo à direita'),
      ])
        MenuItemButton(
          key: Key('insertDock-${d.name}'),
          leadingIcon: MenuMark.radio(m.dock == d),
          onPressed: () => mx.setDock(i, d),
          child: Text(name),
        ),
      MenuItemButton(
        shortcut: const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true),
        onPressed: () => mx.moveInsert(i, -1),
        child: const Text('Mover para a esquerda'),
      ),
      MenuItemButton(
        shortcut: const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true),
        onPressed: () => mx.moveInsert(i, 1),
        child: const Text('Mover para a direita'),
      ),
    ],
    const MenuSeparator(),
    PresetSubmenu(
      owner: owner,
      kind: PresetKind.mixer,
      type: kInsertPresetType,
      suggested: m.name,
      data: () => insertPresetData(m),
      onLoad: (x) {
        final s = insertSoundOf(x);
        return s != null && mx.setSound(i, s);
      },
    ),
  ];
}

/// Hint after a move or a refused one.
void moveSelectedInsert(WidgetRef ref, int dir) {
  final sel = ref.read(selectedInsertProvider);
  if (ref.read(mixerProvider.notifier).moveInsert(sel, dir)) {
    final now = ref.read(selectedInsertProvider);
    ref.read(hintProvider.notifier).show('${ref.read(mixerProvider)[now].name}: posição $now');
  }
}
