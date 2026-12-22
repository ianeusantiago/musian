import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/browser_drag.dart';
import '../../state/file_search.dart';
import '../../state/hint.dart';
import '../../state/plugin_catalog.dart';
import '../../theme/musian_theme.dart';
import '../channel_rack/rack_menus.dart' show guardLoad;
import '../chrome/glass_panel.dart';
import '../windows/window_manager.dart';
import 'drag.dart';
import 'search_field.dart';

/// Whether the Plugin Picker (F8) is open.
class PluginPickerOpen extends Notifier<bool> {
  @override
  bool build() => false;
  void toggle() => state = !state;
  void close() => state = false;
}

final pluginPickerProvider = NotifierProvider<PluginPickerOpen, bool>(PluginPickerOpen.new);

/// The Plugin Picker over the whole window while open.
class PluginPickerLayer extends ConsumerWidget {
  const PluginPickerLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(pluginPickerProvider) ? const Positioned.fill(child: PluginPicker()) : const SizedBox.shrink();
}

/// Every plugin by category. A click adds (instrument: rack; effect: first
/// free slot of the selected insert); dragging takes it to a place; Esc or a
/// click outside closes.
class PluginPicker extends ConsumerStatefulWidget {
  const PluginPicker({super.key});

  @override
  ConsumerState<PluginPicker> createState() => _PluginPickerState();
}

class _PluginPickerState extends ConsumerState<PluginPicker> {
  final _query = TextEditingController();
  final _focus = FocusNode(debugLabel: 'pickerSearch');

  /// One is being dragged: the picker is out of the way of the targets.
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    // Autofocus would leave the keyboard where it is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _close() => ref.read(pluginPickerProvider.notifier).close();

  void _add(PluginEntry e) {
    final wm = ref.read(windowManagerProvider.notifier);
    if (!e.isEffect) wm.open(WindowKind.channelRack);
    guardLoad(ref, () => ref.read(pluginActionsProvider).add(e));
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final words = searchWords(_query.text);
    final all = [
      for (final e in ref.watch(pluginCatalogProvider))
        if (matchesWords(foldName('${e.name} ${e.category}'), words)) e,
    ];
    const head = TextStyle(fontSize: 10, letterSpacing: 1, color: Color(0xCCFFFFFF), fontWeight: FontWeight.w600);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: IgnorePointer(
        ignoring: _dragging,
        child: Opacity(
          opacity: _dragging ? 0 : 1,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: const Key('pickerOutside'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _close,
                  child: const ColoredBox(color: Color(0x33000000)),
                ),
              ),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720, maxHeight: 520),
                  // Clicks between the plugins do not close it.
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: GlassPanel(
                      radius: BorderRadius.circular(8),
                      child: Padding(
                        key: const Key('pluginPicker'),
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            MusianSearchField(
                              fieldKey: const Key('pickerSearch'),
                              controller: _query,
                              focusNode: _focus,
                              keepFocus: true,
                              hint: 'Procurar plugin (Enter: adicionar o primeiro)',
                              onChanged: (_) => setState(() {}),
                              onEscape: _close,
                              onSubmitted: () => all.isEmpty ? null : _add(all.first),
                            ),
                            const SizedBox(height: 6),
                            Flexible(
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (final c in {for (final e in all) e.category}) ...[
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(2, 8, 0, 4),
                                        child: Text(c.toUpperCase(), style: head),
                                      ),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          for (final e in all)
                                            if (e.category == c)
                                              BrowserDraggable(
                                                data: PluginDrag(e),
                                                onStarted: () => setState(() => _dragging = true),
                                                onEnd: () {
                                                  if (mounted) _close();
                                                },
                                                child: _Tile(entry: e, onTap: () => _add(e)),
                                              ),
                                        ],
                                      ),
                                    ],
                                    if (all.isEmpty)
                                      const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: Text('Nada encontrado',
                                            style: TextStyle(fontSize: 12, color: Color(0xCCFFFFFF))),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tile extends ConsumerStatefulWidget {
  const _Tile({required this.entry, required this.onTap});
  final PluginEntry entry;
  final VoidCallback onTap;

  @override
  ConsumerState<_Tile> createState() => _TileState();
}

class _TileState extends ConsumerState<_Tile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final e = widget.entry;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hover = true);
        ref.read(hintProvider.notifier).show(e.isEffect
            ? 'Clique: insert selecionado  |  Arrastar: slot do Mixer'
            : 'Clique ou arrastar: Channel Rack');
      },
      onExit: (_) {
        setState(() => _hover = false);
        ref.read(hintProvider.notifier).clear();
      },
      child: GestureDetector(
        key: Key('pick-${e.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: 108,
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: _hover ? Color.lerp(p.panel, p.accent, .25) : p.panel.withValues(alpha: .92),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: _hover ? p.accent : p.gridLine),
          ),
          child: Row(
            children: [
              Icon(e.isEffect ? Icons.tune : Icons.piano,
                  size: 14, color: Theme.of(context).brightness == Brightness.dark ? p.phosphor : p.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(e.name,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.text)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
