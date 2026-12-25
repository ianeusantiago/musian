import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import '../../state/channel_rack.dart';
import '../../state/instruments.dart';
import '../../state/midi_io.dart';
import '../../state/patterns.dart';
import '../../state/project_file.dart';
import '../../state/templates.dart';
import '../../state/visuals.dart' show scenesProvider;
import '../../theme/settings.dart';
import '../browser/plugin_picker.dart';
import '../controls/desktop_menu.dart';
import '../windows/window_manager.dart';
import 'template_dialog.dart';

const double kMenuBarHeight = 26;

/// Glass top menu (mockup v4 `.menubar`): wordmark plus FL-ordered menus.
class ShellMenuBar extends ConsumerWidget {
  const ShellMenuBar({
    super.key,
    required this.onImport,
    required this.onFocusPlaylist,
    required this.onImportMidi,
    this.onNew,
    this.onOpen,
    this.onOpenRecent,
    this.onNewFromTemplate,
    this.onExport,
    this.onToggleBrowser,
  });

  final VoidCallback? onExport;
  final VoidCallback? onToggleBrowser;

  final VoidCallback onImport;
  final VoidCallback onImportMidi;
  final VoidCallback? onNew;
  final VoidCallback? onOpen;
  final void Function(String path)? onOpenRecent;
  final void Function(TemplateInfo template)? onNewFromTemplate;
  final VoidCallback onFocusPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final templates = ref.watch(templatesProvider);
    final wm = ref.read(windowManagerProvider.notifier);
    final file = ref.read(projectFileProvider.notifier);
    const soon = [MenuItemButton(onPressed: null, child: Text('em breve'))];
    return SizedBox(
      height: kMenuBarHeight,
      child: BarScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Text(
                  'MUSIAN',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(width: 4),
                _Menu('Arquivo', [
                  MenuItemButton(
                    onPressed: onNew,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyN, control: true),
                    child: const Text('Novo'),
                  ),
                  SubmenuButton(
                    menuChildren: [
                      if (templates.isEmpty)
                        const MenuItemButton(onPressed: null, child: Text('Nenhum modelo salvo')),
                      for (final t in templates)
                        MenuItemButton(
                          onPressed: onNewFromTemplate == null ? null : () => onNewFromTemplate!(t),
                          child: Text(t.name),
                        ),
                    ],
                    child: const Text('Novo a partir de modelo'),
                  ),
                  MenuItemButton(
                    onPressed: onOpen,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyO, control: true),
                    child: const Text('Abrir…'),
                  ),
                  MenuItemButton(
                    onPressed: file.save,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyS, control: true),
                    child: const Text('Salvar'),
                  ),
                  MenuItemButton(
                    onPressed: file.saveAs,
                    shortcut:
                        const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true),
                    child: const Text('Salvar como…'),
                  ),
                  MenuItemButton(
                    onPressed: () => showSaveTemplateDialog(context),
                    child: const Text('Salvar como modelo…'),
                  ),
                  const MenuSeparator(),
                  MenuItemButton(
                    onPressed: onImport,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyI, control: true),
                    child: const Text('Importar áudio…'),
                  ),
                  MenuItemButton(
                    onPressed: onImportMidi,
                    child: const Text('Importar MIDI…'),
                  ),
                  MenuItemButton(
                    onPressed: onExport,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyR, control: true),
                    child: const Text('Exportar…'),
                  ),
                  MenuItemButton(
                    onPressed: () => ref.read(midiIoProvider).export(song: false),
                    child: const Text('Exportar MIDI do pattern…'),
                  ),
                  MenuItemButton(
                    onPressed: () => ref.read(midiIoProvider).export(song: true),
                    child: const Text('Exportar MIDI da música…'),
                  ),
                  if (settings.recentProjects.isNotEmpty) ...[
                    const MenuSeparator(),
                    for (final (i, path) in settings.recentProjects.indexed)
                      MenuItemButton(
                        key: Key('recent-$i'),
                        onPressed: onOpenRecent == null ? null : () => onOpenRecent!(path),
                        child: Text('${i + 1}  ${path.split(RegExp(r'[\\/]')).last}'),
                      ),
                  ],
                ]),
                const _Menu('Editar', soon),
                _Menu('Adicionar', [
                  MenuItemButton(onPressed: onImport, child: const Text('Sample de áudio…')),
                  MenuItemButton(
                    onPressed: () => ref.read(channelRackProvider.notifier).addSynthUndoable(),
                    child: const Text('Musian Synth'),
                  ),
                  for (final s in kInstruments)
                    MenuItemButton(
                      onPressed: () => s.add(ref.read(channelRackProvider.notifier)),
                      child: Text(s.name),
                    ),
                ]),
                _Menu('Patterns', [
                  MenuItemButton(
                    onPressed: () => ref.read(patternsProvider.notifier).createNext(),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f4),
                    child: const Text('Novo'),
                  ),
                  MenuItemButton(
                    onPressed: () => ref.read(patternRenameRequestProvider.notifier).request(),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f2),
                    child: const Text('Renomear'),
                  ),
                  MenuItemButton(
                    onPressed: () {
                      final p = ref.read(patternsProvider.notifier);
                      p.clone(p.currentId);
                    },
                    child: const Text('Clonar'),
                  ),
                  MenuItemButton(
                    onPressed: ref.watch(patternsProvider.select((s) => s.patterns.length > 1))
                        ? () {
                            final p = ref.read(patternsProvider.notifier);
                            p.delete(p.currentId);
                          }
                        : null,
                    child: const Text('Apagar'),
                  ),
                ]),
                _Menu('Ver', [
                  MenuItemButton(
                    onPressed: onFocusPlaylist,
                    shortcut: const SingleActivator(LogicalKeyboardKey.f5),
                    child: const Text('Playlist'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.channelRack),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f6),
                    child: const Text('Channel Rack'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.pianoRoll),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f7),
                    child: const Text('Piano Roll'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.mixer),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f9),
                    child: const Text('Mixer'),
                  ),
                  MenuItemButton(
                    onPressed: onToggleBrowser,
                    shortcut: const SingleActivator(LogicalKeyboardKey.f8, alt: true),
                    child: const Text('Browser'),
                  ),
                  MenuItemButton(
                    onPressed: ref.read(pluginPickerProvider.notifier).toggle,
                    shortcut: const SingleActivator(LogicalKeyboardKey.f8),
                    child: const Text('Plugin Picker'),
                  ),
                  const MenuSeparator(),
                  MenuItemButton(onPressed: () => wm.toggle(WindowKind.clock), child: const Text('Relógio grande')),
                  MenuItemButton(
                      onPressed: () => wm.toggle(WindowKind.performance), child: const Text('Monitor de desempenho')),
                  MenuItemButton(onPressed: () => ref.read(scenesProvider.notifier).open(), child: const Text('Cenas')),
                ]),
                _Menu('Opções', [
                  const MenuCaption('Tema'),
                  for (final id in MusianThemeId.values)
                    MenuItemButton(
                      key: Key('theme-${id.name}'),
                      leadingIcon: MenuMark.radio(settings.themeId == id),
                      onPressed: () => ref.read(settingsProvider.notifier).setTheme(id),
                      child: Text(id.displayName),
                    ),
                  const MenuSeparator(),
                  const MenuCaption('Intensidade do vidro'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                    child: Row(
                      children: [
                        ThinSlider(
                          value: settings.glassIntensity,
                          onChanged: ref.read(settingsProvider.notifier).setGlassIntensity,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(settings.glassIntensity * 100).round()}%',
                          style: musianMono.copyWith(
                            fontSize: 11,
                            color: Theme.of(context).extension<MusianPalette>()!.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const MenuSeparator(),
                  MenuItemButton(
                    key: const Key('stretchToBpm'),
                    closeOnActivate: false,
                    leadingIcon: MenuMark.check(settings.stretchSamplesToBpm),
                    onPressed: () => ref
                        .read(settingsProvider.notifier)
                        .setStretchSamplesToBpm(!settings.stretchSamplesToBpm),
                    child: const Text('Ajustar samples ao BPM do projeto'),
                  ),
                  const MenuSeparator(),
                  const MenuCaption('Compensação de latência (ms)'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                    child: Row(
                      children: [
                        ThinSlider(
                          key: const Key('latencyComp'),
                          value: (settings.latencyCompMs + 200) / 400,
                          onChanged: (v) => ref
                              .read(settingsProvider.notifier)
                              .setLatencyCompMs((v * 400 - 200).round()),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${settings.latencyCompMs} ms',
                          style: musianMono.copyWith(
                            fontSize: 11,
                            color: Theme.of(context).extension<MusianPalette>()!.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ]),
                const _Menu('Ferramentas', soon),
                const _Menu('Ajuda', soon),
              ],
            ),
          ),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.label, this.items);
  final String label;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: items,
    builder: (context, ctl, _) => _MenuTitle(
      open: ctl.isOpen,
      onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            letterSpacing: .3,
            shadows: [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
          ),
        ),
      ),
    ),
  );
}

/// Lays [child] out at least as wide as the bar; scrolls instead of
/// overflowing when the window is narrower than the content.
class BarScroll extends StatelessWidget {
  const BarScroll({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: c.maxWidth, minHeight: c.maxHeight),
        child: child,
      ),
    ),
  );
}

/// Menu-bar title with a flat hover/open highlight (no ripple).
class _MenuTitle extends StatefulWidget {
  const _MenuTitle({required this.open, required this.onTap, required this.child});
  final bool open;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_MenuTitle> createState() => _MenuTitleState();
}

class _MenuTitleState extends State<_MenuTitle> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: GestureDetector(
      onTap: widget.onTap,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: widget.open ? .26 : (_hover ? .16 : 0)),
          borderRadius: BorderRadius.circular(4),
        ),
        child: widget.child,
      ),
    ),
  );
}
