import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/browser.dart';
import '../../state/browser_drag.dart';
import '../../state/channel_rack.dart';
import '../../state/effects.dart';
import '../../state/file_search.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/mixer.dart';
import '../../state/patterns.dart';
import '../../state/plugin_catalog.dart';
import '../../state/project_state.dart';
import '../../state/sample_preview.dart';
import '../../state/templates.dart';
import '../../theme/musian_theme.dart';
import '../channel_rack/rack_menus.dart' show guardLoad;
import '../controls/desktop_menu.dart';
import '../controls/musian_dialog.dart';
import '../instruments/instrument_window.dart';
import '../windows/window_manager.dart';
import 'drag.dart';

const double kBrowserRowHeight = 20;

/// What replaces the project: the shell asks about unsaved work first.
class BrowserActions {
  const BrowserActions({this.openProject, this.openCopy, this.openTemplate, this.importMidi});
  final void Function(String path)? openProject;

  /// As a project without a file.
  final void Function(String path)? openCopy;
  final void Function(TemplateInfo t)? openTemplate;
  final void Function(String path)? importMidi;
}

/// Shows a file in Windows Explorer.
final revealFileProvider = Provider<void Function(String path)>((ref) => (path) {
      unawaited(Process.run('explorer.exe', ['/select,', path.replaceAll('/', r'\')])
          .then<void>((_) {}, onError: (_) => ref.read(hintProvider.notifier).show('Não foi possível abrir o Explorer')));
    });

/// Opens a folder in Windows Explorer.
final openFolderProvider = Provider<void Function(String path)>((ref) => (path) {
      unawaited(Process.run('explorer.exe', [path.replaceAll('/', r'\')])
          .then<void>((_) {}, onError: (_) => ref.read(hintProvider.notifier).show('Não foi possível abrir o Explorer')));
    });

/// The rows of the Browser: mouse, keyboard, right-click menu and dragging.
class BrowserTree extends ConsumerStatefulWidget {
  const BrowserTree({super.key, required this.actions, required this.focusNode});
  final BrowserActions actions;
  final FocusNode focusNode;

  @override
  ConsumerState<BrowserTree> createState() => _BrowserTreeState();
}

class _BrowserTreeState extends ConsumerState<BrowserTree> {
  final _scroll = ScrollController();
  final _menu = MenuController();
  final _box = GlobalKey();
  BrowserNode? _menuNode;

  Browser get _browser => ref.read(browserProvider.notifier);
  SamplePreview get _preview => ref.read(samplePreviewProvider.notifier);
  WindowManager get _wm => ref.read(windowManagerProvider.notifier);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _select(BrowserNode n) => ref.read(browserSelectionProvider.notifier).select(n.id);

  // ---- mouse ----

  void _tap(BrowserNode n, int count) {
    widget.focusNode.requestFocus();
    if (n.kind == NodeKind.info) return;
    _select(n);
    if (count > 1 && (n.open != null || n.kind == NodeKind.addFolder)) return; // the first click did it
    if (n.open != null) return _browser.toggle(n);
    if (count == 2) return _activate(n);
    if (count > 2) return;
    switch (n.kind) {
      case NodeKind.sample:
        _preview.onClick ? _preview.toggle(n.path!) : _preview.select(n.path!);
      case NodeKind.pattern:
        ref.read(patternsProvider.notifier).select(n.ref! as int);
      case NodeKind.channel:
        ref.read(selectedChannelProvider.notifier).select(n.ref! as int);
      case NodeKind.history:
        unawaited(ref.read(historyProvider.notifier).goTo(n.ref! as int));
      case NodeKind.addFolder:
        unawaited(_browser.addPack());
      default:
    }
  }

  /// Double click or Enter.
  void _activate(BrowserNode n) {
    final a = widget.actions;
    switch (n.kind) {
      case NodeKind.section || NodeKind.folder || NodeKind.insert:
        _browser.toggle(n);
      case NodeKind.sample:
        _toRack(n);
      case NodeKind.midi:
        a.importMidi?.call(n.path!);
      case NodeKind.project:
        a.openProject?.call(n.path!);
      case NodeKind.copy:
        a.openCopy?.call(n.path!);
      case NodeKind.template:
        a.openTemplate?.call(n.ref! as TemplateInfo);
      case NodeKind.preset:
        unawaited(loadPreset(ref, n.path!));
      case NodeKind.pattern:
        ref.read(patternsProvider.notifier).select(n.ref! as int);
      case NodeKind.channel:
        final c = ref.read(channelRackProvider.notifier).byId(n.ref! as int);
        if (c == null) return;
        ref.read(selectedChannelProvider.notifier).select(c.id);
        if (c.isSynth) _wm.openSynth(c.id);
        if (c.isSampler) _wm.openChannelSettings(c.id);
        if (c.instrument != null) openInstrumentWindow(ref, c.id);
      case NodeKind.effect:
        final (i, k) = n.ref! as (int, int);
        ref.read(selectedInsertProvider.notifier).select(i);
        _wm.openEffect(i, k, size: ref.read(mixerProvider)[i].slots[k].spec?.windowSize ?? kFxWindowSize);
      case NodeKind.automation:
        _wm.openAutomation(n.ref! as int);
      case NodeKind.history:
        unawaited(ref.read(historyProvider.notifier).goTo(n.ref! as int));
      case NodeKind.plugin:
        final e = n.ref! as PluginEntry;
        unawaited(guardLoad(ref, () async {
          await ref.read(pluginActionsProvider).add(e);
          if (!e.isEffect && mounted) _wm.open(WindowKind.channelRack);
        }));
      case NodeKind.addFolder:
        unawaited(_browser.addPack());
      case NodeKind.info:
    }
  }

  void _toRack(BrowserNode n) => unawaited(guardLoad(ref, () async {
        final id = await ref.read(channelRackProvider.notifier).addUndoable(n.path!);
        if (id > 0 && mounted) _wm.open(WindowKind.channelRack);
      }));

  /// On a new track, at the playhead.
  void _toPlaylist(BrowserNode n) => unawaited(guardLoad(ref, () async {
        await ref
            .read(projectProvider.notifier)
            .addFileAt(n.path!, frame: ref.read(projectProvider).positionFrames);
      }));

  // ---- keyboard ----

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed) return KeyEventResult.ignored;
    final rows = ref.read(browserRowsProvider);
    if (rows.isEmpty) return KeyEventResult.ignored;
    final id = ref.read(browserSelectionProvider);
    final at = rows.indexWhere((r) => r.id == id);
    final n = at < 0 ? null : rows[at];
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowDown) {
      _move(rows, at + 1, 1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _move(rows, at < 0 ? 0 : at - 1, -1);
    } else if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.pageUp) {
      final page = _scroll.hasClients ? _scroll.position.viewportDimension ~/ kBrowserRowHeight : 10;
      final to = (at + (k == LogicalKeyboardKey.pageDown ? page : -page)).clamp(0, rows.length - 1);
      _move(rows, to, at < to ? 1 : -1);
    } else if (k == LogicalKeyboardKey.home) {
      _move(rows, 0, 1);
    } else if (k == LogicalKeyboardKey.end) {
      _move(rows, rows.length - 1, -1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      if (n?.open == false) {
        _browser.setOpen(n!, true);
      } else if (n?.open == true) {
        _move(rows, at + 1, 1);
      }
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      if (n?.open == true) {
        _browser.setOpen(n!, false);
      } else if (n != null) {
        for (var i = at - 1; i >= 0; i--) {
          if (rows[i].depth < n.depth) {
            _move(rows, i, -1);
            break;
          }
        }
      }
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (n != null && e is KeyDownEvent) _activate(n);
    } else if (k == LogicalKeyboardKey.escape) {
      _preview.stop();
    } else if (e.character case final ch? when RegExp(r'^[\p{L}\p{N}]$', unicode: true).hasMatch(ch)) {
      // The next row that starts so, around the end.
      final want = foldName(ch);
      for (var i = 1; i <= rows.length; i++) {
        final r = rows[(at + i) % rows.length];
        if (r.kind == NodeKind.info || !foldName(r.name).startsWith(want)) continue;
        _move(rows, (at + i) % rows.length, 1);
        break;
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Selects row [to] (past "Lendo…" and such, going [dir]); samples sound.
  void _move(List<BrowserNode> rows, int to, int dir) {
    while (to >= 0 && to < rows.length && rows[to].kind == NodeKind.info) {
      to += dir;
    }
    if (to < 0 || to >= rows.length) return;
    final n = rows[to];
    _select(n);
    if (n.kind == NodeKind.sample) _preview.onClick ? _preview.play(n.path!) : _preview.select(n.path!);
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = to * kBrowserRowHeight, bottom = top + kBrowserRowHeight;
    if (top < pos.pixels) pos.jumpTo(top);
    if (bottom > pos.pixels + pos.viewportDimension) pos.jumpTo(bottom - pos.viewportDimension);
  }

  // ---- right-click menu ----

  void _openMenu(BrowserNode n, Offset global) {
    if (n.kind == NodeKind.info) return;
    widget.focusNode.requestFocus();
    _select(n);
    setState(() => _menuNode = n);
    final box = _box.currentContext!.findRenderObject()! as RenderBox;
    if (_items(n).isEmpty) return _menu.close();
    _menu.open(position: box.globalToLocal(global));
  }

  List<Widget> _items(BrowserNode n) {
    Widget item(String text, VoidCallback f, {Widget? mark}) =>
        MenuItemButton(onPressed: f, leadingIcon: mark, child: Text(text));
    final key = n.favoriteKey, path = n.path;
    final file = path != null && n.kind != NodeKind.section;
    return [
      if (n.kind == NodeKind.sample) ...[
        item('Ouvir', () => _preview.play(path!)),
        item('Adicionar ao Channel Rack', () => _toRack(n)),
        item('Adicionar à Playlist', () => _toPlaylist(n)),
      ],
      if (n.kind == NodeKind.plugin) item('Adicionar', () => _activate(n)),
      if (n.kind == NodeKind.midi) item('Importar', () => _activate(n)),
      if (const {NodeKind.project, NodeKind.copy, NodeKind.template, NodeKind.preset, NodeKind.effect,
          NodeKind.automation, NodeKind.channel}.contains(n.kind))
        item('Abrir', () => _activate(n)),
      if (key != null) ...[
        item('Favorito', () => _browser.toggleFavorite(key),
            mark: MenuMark.check(ref.read(browserFavoritesProvider).contains(key))),
        item('Tags…', () => showTagsDialog(context, ref, key, n.name)),
      ],
      if (file) ...[
        item('Mostrar no Explorer', () => ref.read(revealFileProvider)(path)),
        item('Copiar caminho', () {
          Clipboard.setData(ClipboardData(text: path));
          ref.read(hintProvider.notifier).show('Caminho copiado');
        }),
      ],
      if (path != null && n.open != null) item('Atualizar', () => _browser.refresh(n)),
      if (n.id == 'packs') item('Adicionar pasta…', _browser.addPack),
      if (n.id == 'packs|$path') item('Tirar da lista', () => _browser.removePack(path!)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final rows = ref.watch(browserRowsProvider);
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _key,
      child: MenuAnchor(
        controller: _menu,
        menuChildren: _menuNode == null ? const [] : _items(_menuNode!),
        child: SizedBox.expand(
          key: _box,
          child: Scrollbar(
            controller: _scroll,
            child: ListView.builder(
              key: const Key('browserTree'),
              controller: _scroll,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              itemExtent: kBrowserRowHeight,
              itemCount: rows.length,
              itemBuilder: (context, i) {
                final n = rows[i];
                final row = _Row(
                  key: ValueKey(n.id),
                  node: n,
                  onTap: (count) => _tap(n, count),
                  onMenu: (at) => _openMenu(n, at),
                );
                final drag = switch (n.kind) {
                  NodeKind.sample => SampleDrag(n.path!),
                  NodeKind.plugin => PluginDrag(n.ref! as PluginEntry),
                  NodeKind.preset => PresetDrag(n.path!),
                  _ => null,
                };
                return drag == null ? row : BrowserDraggable(key: ValueKey(n.id), data: drag, child: row);
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Loads a preset where it fits and says where, or why not.
Future<void> loadPreset(WidgetRef ref, String path, {int? insert, int? slot, int? channel}) async {
  final hint = ref.read(hintProvider.notifier);
  hint.show(await ref.read(presetLoaderProvider)(path, insert: insert, slot: slot, channel: channel));
}

class _Row extends ConsumerStatefulWidget {
  const _Row({super.key, required this.node, required this.onTap, required this.onMenu});
  final BrowserNode node;

  /// Taps in a row: 1, 2…
  final void Function(int count) onTap;
  final void Function(Offset global) onMenu;

  @override
  ConsumerState<_Row> createState() => _RowState();
}

class _RowState extends ConsumerState<_Row> {
  bool _hover = false;

  static String _hint(BrowserNode n) => switch (n.kind) {
        NodeKind.section || NodeKind.folder || NodeKind.insert => 'Clique: abrir ou fechar',
        NodeKind.sample => 'Clique: ouvir  |  Duplo clique: Channel Rack  |  Arrastar: rack, canal ou Playlist',
        NodeKind.midi => 'Duplo clique: importar o MIDI',
        NodeKind.project || NodeKind.copy || NodeKind.template => 'Duplo clique: abrir',
        NodeKind.preset => 'Duplo clique: abrir  |  Arrastar: slot do Mixer ou canal',
        NodeKind.pattern => 'Clique: selecionar o pattern',
        NodeKind.channel => 'Clique: selecionar o canal  |  Duplo clique: abrir',
        NodeKind.effect || NodeKind.automation => 'Duplo clique: abrir',
        NodeKind.history => 'Clique: desfazer ou refazer até aqui',
        NodeKind.plugin => (n.ref! as PluginEntry).isEffect
            ? 'Duplo clique: insert selecionado  |  Arrastar: slot do Mixer'
            : 'Duplo clique ou arrastar: Channel Rack',
        NodeKind.addFolder => 'Clique: escolher uma pasta de samples',
        NodeKind.info => '',
      };

  static IconData? _icon(NodeKind k) => switch (k) {
        NodeKind.sample => Icons.graphic_eq,
        NodeKind.midi => Icons.piano,
        NodeKind.project || NodeKind.copy || NodeKind.template => Icons.description_outlined,
        NodeKind.preset => Icons.tune,
        NodeKind.addFolder => Icons.create_new_folder_outlined,
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final n = widget.node;
    final selected = ref.watch(browserSelectionProvider.select((s) => s == n.id));
    final key = n.favoriteKey;
    final star = key != null && ref.watch(browserFavoritesProvider.select((s) => s.contains(key)));
    final head = dark ? p.phosphor : const Color(0xFF5A2D82);
    final info = n.kind == NodeKind.info;
    final color = n.muted
        ? p.textMuted
        : n.kind == NodeKind.section && n.depth == 0 || n.current
            ? head
            : selected && dark
                ? Colors.white
                : p.text;
    final icon = _icon(n.kind);
    final row = Container(
      padding: EdgeInsets.only(left: 4 + n.depth * 10, right: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        color: selected
            ? p.accent.withValues(alpha: dark ? .45 : .2)
            : _hover && !info
                ? p.accent.withValues(alpha: dark ? .22 : .08)
                : null,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 13,
            child: n.open != null
                ? Text(n.open! ? '▾' : '▸', style: TextStyle(fontSize: 11, color: color))
                : icon != null
                    ? Icon(icon, size: 11, color: p.textMuted)
                    : n.current
                        ? Text('•', style: TextStyle(fontSize: 11, color: color))
                        : null,
          ),
          Expanded(
            child: Text(
              n.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                color: color,
                fontStyle: info ? FontStyle.italic : null,
                fontWeight: n.kind == NodeKind.section && n.depth == 0 ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          if (key != null && (star || _hover))
            GestureDetector(
              key: Key('star-$key'),
              behavior: HitTestBehavior.opaque,
              onTap: () => ref.read(browserProvider.notifier).toggleFavorite(key),
              child: Icon(star ? Icons.star : Icons.star_border, size: 13, color: star ? p.accent : p.textMuted),
            ),
        ],
      ),
    );
    if (info) return row;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hover = true);
        ref.read(hintProvider.notifier).tip(_hint(n));
      },
      onExit: (_) {
        setState(() => _hover = false);
        ref.read(hintProvider.notifier).clear();
      },
      // The first click acts at once; the second one is known as such.
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          SerialTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<SerialTapGestureRecognizer>(
            () => SerialTapGestureRecognizer(allowedButtonsFilter: (b) => b == kPrimaryButton),
            (r) => r.onSerialTapUp = (d) => widget.onTap(d.count),
          ),
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onSecondaryTapUp = (d) => widget.onMenu(d.globalPosition),
          ),
        },
        child: row,
      ),
    );
  }
}

/// Edits the tags of [key] (separated by commas).
Future<void> showTagsDialog(BuildContext context, WidgetRef ref, String key, String name) async {
  final browser = ref.read(browserProvider.notifier);
  final text = TextEditingController(text: ref.read(browserTagsProvider)[key]?.join(', ') ?? '');
  final ok = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Cancelar',
    barrierColor: const Color(0x33000000),
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) {
      final p = Theme.of(context).extension<MusianPalette>()!;
      final border = OutlineInputBorder(borderSide: BorderSide(color: p.gridLine));
      void end(bool ok) => Navigator.of(context).pop(ok);
      return CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => end(false)},
        child: Material(
          type: MaterialType.transparency,
          child: MusianDialog(
            title: 'Tags de $name',
            message: 'Separe com vírgulas. A busca também procura nas tags.',
            actions: [('Salvar', () => end(true)), ('Cancelar', () => end(false))],
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextField(
                key: const Key('tagsField'),
                controller: text,
                autofocus: true,
                maxLength: 200,
                style: TextStyle(fontSize: 12, color: p.text),
                cursorColor: p.accent,
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                  border: border,
                  enabledBorder: border,
                  focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: p.accent)),
                ),
                onSubmitted: (_) => end(true),
              ),
            ),
          ),
        ),
      );
    },
  );
  if (ok ?? false) browser.setTags(key, text.text);
  // The route may still be building with it.
  WidgetsBinding.instance.addPostFrameCallback((_) => text.dispose());
}
