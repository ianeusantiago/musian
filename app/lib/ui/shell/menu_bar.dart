import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import '../../state/audio_editor.dart';
import '../../state/automation.dart';
import '../../state/autosave.dart';
import '../../state/channel_rack.dart';
import '../../state/controller_links.dart';
import '../../state/edit_commands.dart';
import '../../state/effects.dart' show kFxWindowSize;
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/history_labels.dart';
import '../../state/instruments.dart';
import '../../state/last_touched.dart';
import '../../state/midi_io.dart';
import '../../state/mixer.dart';
import '../../state/note_recording.dart';
import '../../state/patterns.dart';
import '../../state/playlist_view.dart';
import '../../state/plugin_catalog.dart';
import '../../state/project_file.dart';
import '../../state/project_state.dart';
import '../../state/templates.dart';
import '../../state/typing_piano.dart';
import '../../state/visuals.dart' show scenesProvider;
import '../../theme/settings.dart';
import '../browser/browser_tree.dart' show openFolderProvider, revealFileProvider;
import '../browser/plugin_picker.dart';
import '../controls/desktop_menu.dart';
import '../controls/menu_entry.dart';
import '../instruments/instrument_window.dart';
import '../settings/settings_window.dart';
import '../windows/layouts.dart';
import '../windows/window_manager.dart';
import 'shell_panel.dart';
import 'template_dialog.dart';

const double kMenuBarHeight = 26;

/// Glass top menu (mockup v4 `.menubar`): wordmark plus FL-ordered menus. The
/// lines of a menu are built when it opens, so they show how things are then:
/// `ref` is theirs, to watch; `act` is the bar's, for what runs once a line was
/// chosen and the menu is gone.
class ShellMenuBar extends ConsumerWidget {
  const ShellMenuBar({
    super.key,
    required this.onImport,
    required this.onFocusPlaylist,
    required this.onImportMidi,
    required this.onCloseAll,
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
  final VoidCallback onCloseAll;

  @override
  Widget build(BuildContext context, WidgetRef act) => SizedBox(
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
                _Menu('Arquivo', (ref) => _file(context, ref, act)),
                _Menu('Editar', (ref) => _edit(ref, act), keepsText: true),
                _Menu('Adicionar', (ref) => _add(ref, act)),
                _Menu('Patterns', (ref) => _patterns(context, ref, act)),
                _Menu('Ver', (ref) => _view(ref, act)),
                _Menu('Opções', (ref) => _options(context, ref, act)),
                _Menu('Ferramentas', (ref) => _tools(ref, act)),
                _Menu('Ajuda', (ref) => _help(ref, act)),
              ],
            ),
          ),
        ),
      );

  List<Widget> _file(BuildContext context, WidgetRef ref, WidgetRef act) {
    final recent = ref.watch(settingsProvider.select((s) => s.recentProjects));
    final templates = ref.watch(templatesProvider);
    final path = ref.watch(projectFileProvider.select((f) => f.path));
    final file = act.read(projectFileProvider.notifier);
    return [
      MenuEntry('Novo', onNew, shortcut: 'new'),
      SubmenuButton(
        menuChildren: [
          if (templates.isEmpty)
            const MenuEntry('Nenhum modelo salvo', null, blocked: 'Salve um em Arquivo > Salvar como modelo'),
          for (final t in templates)
            MenuEntry(t.name, onNewFromTemplate == null ? null : () => onNewFromTemplate!(t)),
        ],
        child: const Text('Novo a partir de modelo'),
      ),
      MenuEntry('Abrir…', onOpen, shortcut: 'open'),
      MenuEntry('Salvar', file.save, shortcut: 'save'),
      MenuEntry('Salvar como…', file.saveAs, shortcut: 'saveAs'),
      MenuEntry('Salvar nova versão', file.saveNewVersion),
      MenuEntry('Salvar como modelo…', () => showSaveTemplateDialog(context)),
      MenuEntry('Abrir pasta do projeto', () => act.read(revealFileProvider)(path!),
          blocked: path == null ? 'O projeto ainda não foi salvo' : null),
      const MenuSeparator(),
      MenuEntry('Importar áudio…', onImport, shortcut: 'import'),
      MenuEntry('Importar MIDI…', onImportMidi),
      MenuEntry('Exportar…', onExport, shortcut: 'export'),
      MenuEntry('Exportar MIDI do pattern…', () => act.read(midiIoProvider).export(song: false)),
      MenuEntry('Exportar MIDI da música…', () => act.read(midiIoProvider).export(song: true)),
      if (recent.isNotEmpty) ...[
        const MenuSeparator(),
        for (final (i, path) in recent.indexed)
          MenuEntry('${i + 1}  ${path.split(RegExp(r'[\\/]')).last}',
              onOpenRecent == null ? null : () => onOpenRecent!(path),
              itemKey: Key('recent-$i')),
      ],
    ];
  }

  List<Widget> _edit(WidgetRef ref, WidgetRef act) {
    ref.watch(historyProvider);
    final f = ref.watch(editFocusProvider);
    final cmds = act.read(editCommandsProvider), h = act.read(historyProvider.notifier);
    Widget step(bool redo) {
      final (name, why) = cmds.stepOf(f, redo: redo);
      return MenuEntry(name, () => cmds.step(f, redo: redo),
          shortcut: redo ? 'redo' : 'undo', blocked: why, keepFocus: true);
    }

    Widget action(EditAction a, String name) {
      final why = cmds.blocked(a, f);
      final rack = f.target == EditTarget.channelRack;
      return MenuEntry(name, () => cmds.run(a, f),
          // The key that does this there.
          shortcut: switch (a) {
            _ when f.target == EditTarget.none => null,
            EditAction.duplicate when rack => 'rackClone',
            EditAction.delete when rack => 'rackDelete',
            EditAction.duplicate when f.target != EditTarget.playlist && f.target != EditTarget.pianoRoll => null,
            _ => a.name,
          },
          blocked: why,
          keepFocus: true);
    }

    final labels = h.labels, from = labels.length > 20 ? labels.length - 20 : 0;
    return [
      step(false),
      step(true),
      const MenuSeparator(),
      action(EditAction.cut, 'Recortar'),
      action(EditAction.copy, 'Copiar'),
      action(EditAction.paste, 'Colar'),
      action(EditAction.duplicate, 'Duplicar'),
      action(EditAction.delete, 'Apagar'),
      const MenuSeparator(),
      action(EditAction.selectAll, 'Selecionar tudo'),
      const MenuSeparator(),
      SubmenuButton(
        menuChildren: [
          for (var d = from; d <= labels.length; d++)
            MenuEntry(d == 0 ? 'Início' : historyLabel(labels[d - 1]), () => unawaited(h.goTo(d)),
                leading: MenuMark.radio(d == h.depth)),
        ],
        child: const Text('Histórico'),
      ),
    ];
  }

  List<Widget> _add(WidgetRef ref, WidgetRef act) {
    final rack = act.read(channelRackProvider.notifier);
    final sel = ref.watch(selectedInsertProvider);
    final insert = ref.watch(mixerProvider.select((m) => m[sel]));
    final full = insert.slots.every((s) => !s.isEmpty) ? 'Sem slot livre em ${insert.name}' : null;
    final effects = [for (final e in ref.watch(pluginCatalogProvider)) if (e.isEffect) e];
    final last = ref.watch(lastTouchedProvider);
    final touched = act.read(lastTouchedProvider.notifier);
    return [
      MenuEntry('Sample de áudio…', onImport),
      MenuEntry('Musian Synth', rack.addSynthUndoable),
      for (final s in kInstruments) MenuEntry(s.name, () => s.add(rack)),
      MenuEntry('Layer', rack.addLayer),
      const MenuSeparator(),
      SubmenuButton(
        menuChildren: [
          MenuCaption('Em ${insert.name}'),
          for (final c in {for (final e in effects) e.category})
            SubmenuButton(
              menuChildren: [
                for (final e in effects)
                  if (e.category == c)
                    MenuEntry(e.name, () => unawaited(act.read(pluginActionsProvider).add(e)), blocked: full),
              ],
              child: Text(c),
            ),
        ],
        child: const Text('Efeito'),
      ),
      const MenuSeparator(),
      last != null && touched.valid
          ? MenuEntry('Automação: ${last.name}', touched.automate)
          : const MenuEntry('Automação do último controle', null, blocked: 'Mexa antes em um botão ou fader'),
    ];
  }

  List<Widget> _patterns(BuildContext context, WidgetRef ref, WidgetRef act) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = ref.watch(patternsProvider);
    final pats = act.read(patternsProvider.notifier);
    final id = m.current, at = m.patterns.indexWhere((x) => x.id == id);
    final used = pats.usedChannels(id).toSet();
    // In the order of the rack.
    final split = [for (final c in ref.watch(channelRackProvider)) if (used.contains(c.id)) (c.id, c.name)];
    return [
      MenuEntry('Novo', pats.create),
      MenuEntry('Próximo vazio', pats.createNext, shortcut: 'nextPattern'),
      MenuEntry('Renomear', () => act.read(patternRenameRequestProvider.notifier).request(), shortcut: 'renamePattern'),
      MenuEntry('Clonar', () => pats.clone(id)),
      MenuEntry('Dividir por canal', () => pats.split(id, split),
          blocked: split.length < 2 ? 'O pattern usa menos de dois canais' : null),
      const MenuSeparator(),
      MenuEntry('Mover para cima', () => pats.move(id, -1), blocked: at == 0 ? 'Já é o primeiro' : null),
      MenuEntry('Mover para baixo', () => pats.move(id, 1),
          blocked: at == m.patterns.length - 1 ? 'Já é o último' : null),
      SubmenuButton(
        menuChildren: [
          for (final (k, c) in p.trackStrip.indexed)
            MenuItemButton(
              key: Key('patternColor$k'),
              leadingIcon: MenuMark.radio(m.currentPattern.colorIndex % p.trackStrip.length == k),
              onPressed: () => pats.setColor(id, k),
              child: Container(width: 40, height: 10, color: c),
            ),
        ],
        child: const Text('Cor'),
      ),
      const MenuSeparator(),
      MenuEntry('Apagar', () => pats.delete(id), blocked: m.patterns.length < 2 ? 'É o único pattern' : null),
    ];
  }

  List<Widget> _view(WidgetRef ref, WidgetRef act) {
    final windows = ref.watch(windowManagerProvider);
    final wm = act.read(windowManagerProvider.notifier);
    final ch = ref.watch(selectedChannelModelProvider);
    final insert = ref.watch(selectedInsertProvider);
    final slots = ref.watch(mixerProvider.select((m) => m[insert].slots));
    final slot = slots.indexWhere((s) => !s.isEmpty);
    final autos = ref.watch(automationsProvider);
    final mine = ref.watch(myLayoutProvider);
    final none = windows.isEmpty ? 'Nenhuma janela aberta' : null;
    MenuEntry window(String name, WindowKind k, String shortcut) =>
        MenuEntry(name, () => wm.toggle(k), shortcut: shortcut);
    return [
      MenuEntry('Playlist', onFocusPlaylist, shortcut: 'playlist'),
      window('Channel Rack', WindowKind.channelRack, 'channelRack'),
      window('Piano Roll', WindowKind.pianoRoll, 'pianoRoll'),
      window('Mixer', WindowKind.mixer, 'mixer'),
      MenuEntry('Browser', onToggleBrowser, shortcut: 'browser'),
      MenuEntry('Plugin Picker', act.read(pluginPickerProvider.notifier).toggle, shortcut: 'picker'),
      window('Configurações', WindowKind.settings, 'settings'),
      const MenuSeparator(),
      window('Relógio grande', WindowKind.clock, 'clock'),
      window('Monitor de desempenho', WindowKind.performance, 'performance'),
      MenuEntry('Cenas', () => act.read(scenesProvider.notifier).open(), shortcut: 'scenes'),
      const MenuSeparator(),
      MenuEntry('Janela do canal', () {
        if (ch!.isSynth) {
          wm.openSynth(ch.id);
        } else if (ch.isSampler) {
          wm.openChannelSettings(ch.id);
        } else {
          openInstrumentWindow(act, ch.id);
        }
      },
          blocked: ch == null
              ? 'Selecione um canal no Channel Rack'
              : !ch.isSynth && !ch.isSampler && ch.instrument == null
                  ? '${ch.name} não tem janela'
                  : null),
      MenuEntry('Janela do efeito',
          () => wm.openEffect(insert, slot, size: slots[slot].spec?.windowSize ?? kFxWindowSize),
          blocked: slot < 0 ? 'O insert selecionado não tem efeitos' : null),
      MenuEntry('Editor de automação', () => wm.openAutomation(autos.last.id),
          blocked: autos.isEmpty ? 'O projeto não tem automações' : null),
      const MenuSeparator(),
      MenuEntry('Organizar janelas', wm.arrange, blocked: none),
      SubmenuButton(
        menuChildren: [
          for (final MapEntry(key: name, value: l) in kLayouts.entries) MenuEntry(name, () => showLayout(wm, l)),
          const MenuSeparator(),
          MenuEntry('Meu layout', () => wm.show(mine!), blocked: mine == null ? 'Nenhum layout guardado' : null),
          MenuEntry('Guardar como meu layout', () => keepLayout(act),
              blocked: canKeepLayout(windows) ? null : 'Abra antes o Channel Rack, o Piano Roll ou o Mixer'),
        ],
        child: const Text('Layouts'),
      ),
      MenuEntry('Fechar todas as janelas', onCloseAll, shortcut: 'closeAll', blocked: none),
    ];
  }

  List<Widget> _options(BuildContext context, WidgetRef ref, WidgetRef act) {
    final settings = ref.watch(settingsProvider);
    return [
      for (final t in settingsTabs)
        MenuEntry(
            '${t.label}…',
            () => openSettings(
                act.read(windowManagerProvider.notifier), act.read(settingsTabProvider.notifier), t.id),
            shortcut: t.id == 'project' ? 'projectSettings' : null),
      const MenuSeparator(),
      const MenuCaption('Tema'),
      for (final id in MusianThemeId.values)
        MenuItemButton(
          key: Key('theme-${id.name}'),
          leadingIcon: MenuMark.radio(settings.themeId == id),
          onPressed: () => act.read(settingsProvider.notifier).setTheme(id),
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
              onChanged: act.read(settingsProvider.notifier).setGlassIntensity,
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
        onPressed: () => act.read(settingsProvider.notifier)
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
              onChanged: (v) => act.read(settingsProvider.notifier)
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
    ];
  }

  List<Widget> _tools(WidgetRef ref, WidgetRef act) {
    final ps = act.read(projectProvider.notifier);
    final clip = ref
        .watch(playlistViewProvider.select((v) => v.selection))
        .map(ps.clipById)
        .where((c) => c != null && !c.isPattern && !c.isAutomation && c.path.isNotEmpty)
        .firstOrNull;
    final ch = ref.watch(selectedChannelModelProvider);
    final sampler = ch != null && ch.isSampler && ch.path.isNotEmpty;
    final open = ref.watch(audioEditorProvider) != null;
    final editor = act.read(audioEditorProvider.notifier);
    return [
      MenuEntry('Editor de áudio', () {
        if (clip != null) {
          unawaited(editor.openClip(clip.info.id));
        } else if (sampler) {
          unawaited(editor.openChannel(ch.id));
        } else {
          act.read(windowManagerProvider.notifier).open(WindowKind.audioEditor);
        }
      }, blocked: clip == null && !sampler && !open ? 'Selecione um clipe de áudio ou um canal com sample' : null),
      const MenuSeparator(),
      MenuEntry('Teclado do PC como piano', act.read(typingPianoProvider.notifier).toggle,
          shortcut: 'typing', leading: MenuMark.check(ref.watch(typingPianoProvider.select((s) => s.on)))),
      MenuEntry('Vincular vários controladores', act.read(controllerLinksProvider.notifier).toggleSeveral,
          shortcut: 'linkSeveral', leading: MenuMark.check(ref.watch(controllerLinksProvider.select((s) => s.several)))),
      MenuEntry('Esperar tocar para gravar', act.read(noteRecordingProvider.notifier).toggleWait,
          shortcut: 'waitNote', leading: MenuMark.check(ref.watch(noteRecordingProvider.select((s) => s.wait)))),
      const MenuSeparator(),
      MenuEntry('Limpar samples sem uso', () => unawaited(_cleanSamples(act))),
    ];
  }

  /// The copies Musian extracted from projects that nothing uses any more.
  Future<void> _cleanSamples(WidgetRef act) async {
    final hint = act.read(hintProvider.notifier);
    final freed = await act.read(autosaveProvider.notifier).cleanSamples();
    hint.show(switch (freed) {
      null => 'Não foi possível limpar agora',
      0 => 'Nenhum sample sem uso',
      final n when n < 100 * 1024 => 'Menos de 0,1 MB liberado; seus arquivos não foram tocados',
      final n => '${(n / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB liberados; seus arquivos não foram tocados',
    });
  }

  List<Widget> _help(WidgetRef ref, WidgetRef act) {
    final panel = act.read(shellPanelProvider.notifier);
    return [
      MenuEntry('Atalhos do teclado', () => panel.open(ShellPanelKind.shortcuts)),
      MenuEntry('Pasta de dados', () async {
        final open = act.read(openFolderProvider);
        open((await act.read(appDataRootProvider)()).path);
      }),
      const MenuSeparator(),
      MenuEntry('Sobre o Musian', () => panel.open(ShellPanelKind.about)),
    ];
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.label, this.items, {this.keepsText = false});
  final String label;
  final List<Widget> Function(WidgetRef ref) items;

  /// Clicks here do not count as outside a text field: it stays focused, and
  /// the commands act on it.
  final bool keepsText;

  Widget _region(Widget child) => keepsText ? TextFieldTapRegion(child: child) : child;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      Consumer(
        builder: (_, ref, _) => _region(Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: items(ref),
        )),
      ),
    ],
    builder: (context, ctl, _) => _region(_MenuTitle(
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
    )),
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
