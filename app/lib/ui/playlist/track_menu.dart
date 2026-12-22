import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/history.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../state/track_commands.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

/// Right-click menu of a Playlist track header: rename, colour, mute, lock,
/// group the selected tracks (Shift+G) / with the track above / ungroup, collapse / expand a group.
List<Widget> trackMenuItems(BuildContext context, WidgetRef ref, TrackModel t, VoidCallback onRename) {
  final p = Theme.of(context).extension<MusianPalette>()!;
  final h = ref.read(historyProvider.notifier);
  final m = ref.read(projectProvider);
  final isParent = m.tracks.any((x) => x.group == t.id);
  final groupCmd = groupWithAbove(m, t.id);
  final picked = ref.watch(playlistViewProvider.select((v) => v.trackSelection));
  final several = picked.length > 1 && picked.contains(t.id);
  return [
    MenuItemButton(key: const Key('trackMenuRename'), onPressed: onRename, child: const Text('Renomear')),
    SubmenuButton(
      menuChildren: [
        for (var k = 0; k < p.trackStrip.length; k++)
          MenuItemButton(
            key: Key('trackMenuColor$k'),
            leadingIcon: Container(width: 12, height: 12, color: p.trackStrip[k]),
            trailingIcon: MenuMark.radio(t.colorIndex % p.trackStrip.length == k),
            onPressed: () => h.run(SetTrackPropsCommand(t.id, 'Track color', colorIndex: k)),
            child: Text('Cor ${k + 1}'),
          ),
      ],
      child: const Text('Cor'),
    ),
    MenuItemButton(
      key: const Key('trackMenuMute'),
      leadingIcon: MenuMark.check(t.mute),
      onPressed: () => h.run(ToggleMuteCommand(t.id)),
      child: const Text('Silenciar'),
    ),
    MenuItemButton(
      key: const Key('trackMenuLock'),
      leadingIcon: MenuMark.check(t.locked),
      onPressed: () => h.run(SetTrackPropsCommand(t.id, t.locked ? 'Unlock track' : 'Lock track', locked: !t.locked)),
      child: const Text('Travar'),
    ),
    if (several)
      MenuItemButton(
        key: const Key('trackMenuGroupSelected'),
        shortcut: const SingleActivator(LogicalKeyboardKey.keyG, shift: true),
        onPressed: () {
          final cmd = groupTracks(ref.read(projectProvider), picked);
          if (cmd != null) h.run(cmd);
        },
        child: const Text('Agrupar pistas selecionadas'),
      ),
    if (t.group != 0)
      MenuItemButton(
        key: const Key('trackMenuUngroup'),
        onPressed: () => h.run(SetTrackPropsCommand(t.id, 'Ungroup track', group: 0)),
        child: const Text('Desagrupar'),
      )
    else
      MenuItemButton(
        key: const Key('trackMenuGroup'),
        onPressed: groupCmd == null ? null : () => h.run(groupCmd),
        child: const Text('Agrupar com a pista acima'),
      ),
    if (isParent)
      MenuItemButton(
        key: const Key('trackMenuCollapse'),
        onPressed: () => h.run(SetTrackPropsCommand(t.id, t.collapsed ? 'Expand group' : 'Collapse group',
            collapsed: !t.collapsed)),
        child: Text(t.collapsed ? 'Expandir grupo' : 'Recolher grupo'),
      ),
  ];
}
