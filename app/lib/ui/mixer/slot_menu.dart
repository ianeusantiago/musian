import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/preset_store.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import 'preset_menu.dart';

/// The effect "Copiar" took, for "Colar" in any slot of any project.
class FxClipboard extends Notifier<FxSlot?> {
  @override
  FxSlot? build() => null;
  void copy(FxSlot s) => state = s;
}

final fxClipboardProvider = NotifierProvider<FxClipboard, FxSlot?>(FxClipboard.new);

/// Slot being dragged and the one under the mouse, or null.
class FxSlotDrag extends Notifier<({int from, int to})?> {
  @override
  ({int from, int to})? build() => null;
  void set(({int from, int to})? v) {
    if (v != state) state = v;
  }
}

final fxSlotDragProvider = NotifierProvider<FxSlotDrag, ({int from, int to})?>(FxSlotDrag.new);

/// Colour choices for a menu: the palette's strips, then none.
List<Widget> colorMenuItems(MusianPalette p, String keyPrefix, ValueChanged<int?> onPick) => [
      for (final (k, c) in p.trackStrip.indexed)
        MenuItemButton(
          key: Key('$keyPrefix$k'),
          onPressed: () => onPick(k),
          child: Container(width: 40, height: 10, color: c),
        ),
      MenuItemButton(key: Key('${keyPrefix}None'), onPressed: () => onPick(null), child: const Text('Sem cor')),
    ];

/// Right-click menu of effect slot [slot] (read when it opens).
List<Widget> slotMenuItems(
  BuildContext owner,
  WidgetRef ref, {
  required int insert,
  required int slot,
  required VoidCallback onReplace,
  required VoidCallback onRename,
  required void Function(int dir) onMove,
}) {
  final p = Theme.of(owner).extension<MusianPalette>()!;
  final mx = ref.read(mixerProvider.notifier);
  final fx = ref.watch(mixerProvider.select((m) => m[insert].slots[slot]));
  final clip = ref.watch(fxClipboardProvider);
  MenuItemButton item(String label, VoidCallback? f, {Key? key}) =>
      MenuItemButton(key: key, onPressed: f, child: Text(label));
  final paste = item('Colar', clip == null ? null : () => mx.putFx(insert, slot, clip, 'Paste effect'));
  return [
    item('Trocar', onReplace),
    if (!fx.isEmpty) ...[
      item('Apagar', () => mx.removeFx(insert, slot)),
      item('Renomear', onRename),
      SubmenuButton(
          menuChildren: colorMenuItems(p, 'fxColor', (c) => mx.setFxColor(insert, slot, c)),
          child: const Text('Cor')),
      const MenuSeparator(),
      item('Copiar', () => ref.read(fxClipboardProvider.notifier).copy(fx)),
    ],
    paste,
    if (!fx.isEmpty) ...[
      const MenuSeparator(),
      item('Restaurar padrão', () => mx.resetFx(insert, slot)),
      PresetSubmenu(
        owner: owner,
        kind: PresetKind.effect,
        type: fxPresetType(fx.type),
        suggested: fx.displayName,
        data: () => fxPresetData(fx.state),
        onLoad: (x) {
          final s = fxStateOf(x, fx.type);
          if (s == null) return false;
          final now = ref.read(mixerProvider)[insert].slots[slot];
          return (now.type == fx.type && now.state == s) || mx.loadFxState(insert, slot, fx.type, s);
        },
      ),
      SubmenuButton(menuChildren: [
        item(fx.onB ? 'Comparar: ouvir A' : 'Comparar: ouvir B', () {
          if (mx.compareFx(insert, slot)) {
            ref.read(hintProvider.notifier).show('Estado ${fx.onB ? 'A' : 'B'}');
          }
        }, key: const Key('fxCompare')),
        item(fx.onB ? 'Copiar B → A' : 'Copiar A → B', () => mx.copyFxState(insert, slot),
            key: const Key('fxCopyState')),
      ], child: const Text('Estado B')),
    ],
    const MenuSeparator(),
    item('Mover para cima', slot > 0 ? () => onMove(-1) : null),
    item('Mover para baixo', slot < kFxSlots - 1 ? () => onMove(1) : null),
  ];
}
