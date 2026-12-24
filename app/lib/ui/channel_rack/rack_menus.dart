import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/channel_groups.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/instruments.dart';
import '../../theme/musian_theme.dart';
import 'graph_editor.dart';

/// Runs [f], turning a decode failure into the usual hint.
Future<void> guardLoad(WidgetRef ref, Future<void> Function() f) async {
  final hint = ref.read(hintProvider.notifier); // the widget may be gone after the load
  try {
    await f();
  } on MusianLoadException {
    hint.show('Não foi possível abrir este arquivo');
  }
}

/// Channel Rack menu (FL §7.5): add, select unused, clone/delete selected,
/// move, sort, group, transpose, Graph Editor.
class RackMenuButton extends ConsumerStatefulWidget {
  const RackMenuButton({super.key});

  @override
  ConsumerState<RackMenuButton> createState() => _RackMenuButtonState();
}

class _RackMenuButtonState extends ConsumerState<RackMenuButton> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final rack = ref.read(channelRackProvider.notifier);
    MenuItemButton item(String label, VoidCallback f, {SingleActivator? shortcut}) =>
        MenuItemButton(onPressed: f, shortcut: shortcut, child: Text(label));
    return MenuAnchor(
      controller: _menu,
      menuChildren: [
        item('Adicionar sample…', () => guardLoad(ref, () async => await rack.addFromPicker())),
        item('Adicionar Musian Synth', rack.addSynthUndoable),
        for (final s in kInstruments) item('Adicionar ${s.name}', () => s.add(rack)),
        item('Adicionar Layer', rack.addLayer),
        const Divider(height: 1),
        item('Selecionar não usados', rack.selectUnused),
        item('Clonar selecionados', rack.cloneTargets,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyC, alt: true)),
        item('Apagar selecionados', rack.removeTargets,
            shortcut: const SingleActivator(LogicalKeyboardKey.delete, alt: true)),
        item('Mover para cima', () => rack.moveTargets(-1)),
        item('Mover para baixo', () => rack.moveTargets(1)),
        const Divider(height: 1),
        item('Ordenar por cor', () => rack.sortBy(RackSort.color)),
        item('Ordenar por nome', () => rack.sortBy(RackSort.name)),
        item('Ordenar por faixa do Mixer', () => rack.sortBy(RackSort.mixerTrack)),
        item('Ordenar por tipo', () => rack.sortBy(RackSort.type)),
        const Divider(height: 1),
        item('Agrupar selecionados', rack.groupTargets,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyG, alt: true)),
        item('Transpor +1 semitom', () => rack.transpose(1)),
        item('Transpor −1 semitom', () => rack.transpose(-1)),
        item('Transpor +1 oitava', () => rack.transpose(12)),
        item('Transpor −1 oitava', () => rack.transpose(-12)),
        const Divider(height: 1),
        item('Graph Editor', ref.read(graphEditorProvider.notifier).toggle,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyK, control: true)),
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref.read(hintProvider.notifier).show('Clique: menu do Channel Rack'),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: GestureDetector(
          key: const Key('rackMenu'),
          behavior: HitTestBehavior.opaque,
          onTap: () => _menu.isOpen ? _menu.close() : _menu.open(),
          child: Container(
            height: 18,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: p.gridLine),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text('≡ Canais', style: TextStyle(fontSize: 11, color: p.text)),
          ),
        ),
      ),
    );
  }
}

/// Group filter dropdown: "Todos" or one group name (FL §7.6).
class GroupFilterButton extends ConsumerStatefulWidget {
  const GroupFilterButton({super.key});

  @override
  ConsumerState<GroupFilterButton> createState() => _GroupFilterButtonState();
}

class _GroupFilterButtonState extends ConsumerState<GroupFilterButton> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final filter = ref.watch(rackGroupFilterProvider);
    final names = groupNames(ref.watch(channelRackProvider).map((c) => c.group));
    final set = ref.read(rackGroupFilterProvider.notifier).set;
    return MenuAnchor(
      controller: _menu,
      menuChildren: [
        MenuItemButton(onPressed: () => set(null), child: const Text(kAllGroupsLabel)),
        for (final n in names) MenuItemButton(onPressed: () => set(n), child: Text(n)),
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref.read(hintProvider.notifier).show('Filtro de grupo  |  Alt+G: agrupar selecionados'),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: GestureDetector(
          key: const Key('groupFilter'),
          behavior: HitTestBehavior.opaque,
          onTap: () => _menu.isOpen ? _menu.close() : _menu.open(),
          child: Container(
            height: 18,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: p.gridLine),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text('${filter ?? kAllGroupsLabel} ▾', style: TextStyle(fontSize: 11, color: p.text)),
          ),
        ),
      ),
    );
  }
}
