import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/mixer_view.dart';
import '../../theme/musian_theme.dart';
import 'eq_panel.dart';
import 'fx_slots.dart';
import 'insert_look_dialog.dart';
import 'insert_menu.dart';
import 'insert_strip.dart';
import 'mixer_layout.dart';

/// F9 Mixer: Master, "C" and the inserts docked on the left; the others in a
/// scrolling centre that only builds the strips on screen; those docked on the
/// right; then the EQ and effects of the selected insert.
/// Keys (Mixer focused, not typing): F2 name, colour and icon; Ctrl+L route
/// the selected channel to the selected insert; Ctrl+Shift+L route several to
/// consecutive ones; Alt+Left/Right move the insert; Alt+W waveform meters.
class MixerView extends ConsumerStatefulWidget {
  const MixerView({super.key});

  @override
  ConsumerState<MixerView> createState() => _MixerViewState();
}

class _MixerViewState extends ConsumerState<MixerView> {
  final _focus = FocusNode(debugLabel: 'mixer');
  final _scroll = ScrollController();
  int? _editing;

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _routeSelectedChannel() {
    final ch = ref.read(selectedChannelModelProvider);
    final hint = ref.read(hintProvider.notifier);
    if (ch == null) {
      hint.show('Selecione um canal');
      return;
    }
    final sel = ref.read(selectedInsertProvider);
    ref.read(channelRackProvider.notifier).setInsert(ch.id, sel);
    hint.show('${ch.name} → ${ref.read(mixerProvider)[sel].name}');
  }

  void _routeChannels() {
    final first = math.max(1, ref.read(selectedInsertProvider));
    final r = ref.read(mixerProvider.notifier).routeChannels(first);
    ref.read(hintProvider.notifier).show(r.routed == 0
        ? 'Selecione um canal'
        : '${r.routed} ${r.routed == 1 ? 'canal' : 'canais'} → Insert $first em diante'
            '${r.left == 0 ? '' : ' (${r.left} sem insert livre)'}');
  }

  Future<void> _look() async {
    await showInsertLookDialog(context, ref, ref.read(selectedInsertProvider));
    if (mounted) _focus.requestFocus();
  }

  /// Scrolls the centre so that insert [i] is in view (it may not be built).
  void _reveal(int i) => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final at = _centre(ref.read(mixerProvider)).indexOf(i);
        if (at < 0) return;
        final w = StripMetrics.of(ref.read(mixerViewProvider).layout).extent;
        final pos = _scroll.position;
        final left = at * w, right = left + w;
        if (left < pos.pixels) {
          pos.jumpTo(left);
        } else if (right > pos.pixels + pos.viewportDimension) {
          pos.jumpTo(math.min(right - pos.viewportDimension, pos.maxScrollExtent));
        }
      });

  static List<int> _docked(List<InsertModel> l, InsertDock d) =>
      [for (final m in l) if (m.index != 0 && m.dock == d) m.index];
  static List<int> _centre(List<InsertModel> l) => _docked(l, InsertDock.centre);

  Widget _strip(int i, StripMetrics d) => InsertStrip(
        key: ValueKey(i),
        index: i,
        metrics: d,
        editing: _editing == i,
        onStartRename: () => setState(() => _editing = i),
        onRenameDone: (name) => _renameDone(i, name),
      );

  /// Docked strips: as wide as they are, up to [max]; then they scroll.
  Widget _dock(Key key, List<int> list, StripMetrics d, double max) => SizedBox(
        width: math.min(list.length * d.extent, math.max(d.extent, max)),
        child: ListView.builder(
          key: key,
          scrollDirection: Axis.horizontal,
          itemExtent: d.extent,
          itemCount: list.length,
          itemBuilder: (_, k) => _strip(list[k], d),
        ),
      );

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || _typing) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed && !kb.isAltPressed && !kb.isShiftPressed;
    final alt = kb.isAltPressed && !kb.isControlPressed && !kb.isShiftPressed;
    if (e.logicalKey == LogicalKeyboardKey.f2 && !kb.isControlPressed) {
      _look();
      return KeyEventResult.handled;
    }
    if (alt && e.logicalKey == LogicalKeyboardKey.keyW) {
      ref.read(mixerViewProvider.notifier).toggleWave();
      return KeyEventResult.handled;
    }
    if (alt && (e.logicalKey == LogicalKeyboardKey.arrowLeft || e.logicalKey == LogicalKeyboardKey.arrowRight)) {
      moveSelectedInsert(ref, e.logicalKey == LogicalKeyboardKey.arrowLeft ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (kb.isControlPressed && kb.isShiftPressed && !kb.isAltPressed && e.logicalKey == LogicalKeyboardKey.keyL) {
      _routeChannels();
      return KeyEventResult.handled;
    }
    if (ctrl && e.logicalKey == LogicalKeyboardKey.keyL) {
      _routeSelectedChannel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _renameDone(int i, String? name) {
    if (_editing != i) return;
    setState(() => _editing = null);
    if (name != null) ref.read(mixerProvider.notifier).rename(i, name);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final d = StripMetrics.of(ref.watch(mixerViewProvider.select((v) => v.layout)));
    // Only which strips stand where: each strip watches its own insert.
    final docks = ref.watch(mixerProvider.select((l) => [for (final m in l) m.dock.index].join()));
    final inserts = ref.read(mixerProvider);
    assert(docks.length == inserts.length);
    final left = _docked(inserts, InsertDock.left), right = _docked(inserts, InsertDock.right);
    final centre = _centre(inserts);
    ref.listen(selectedInsertProvider, (_, i) => _reveal(i));
    ref.listen(mixerViewProvider.select((v) => v.layout), (_, _) => _reveal(ref.read(selectedInsertProvider)));
    const panel = 300.0;
    return Focus(
      key: const Key('mixer'),
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Listener(
        onPointerDown: (_) {
          if (_editing == null) _focus.requestFocus();
        },
        child: ColoredBox(
          color: p.content,
          child: LayoutBuilder(builder: (context, box) {
            // A narrow window drops the panel, then the docks shrink.
            final showPanel = box.maxWidth >= panel + 3 * d.extent + 20;
            final free = box.maxWidth - (showPanel ? panel + 1 : 0) - 2 * d.extent - 20;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Column(children: [
                    const MixerBar(),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Padding(padding: const EdgeInsets.only(bottom: 10), child: _strip(0, d)),
                          Padding(padding: const EdgeInsets.only(bottom: 10), child: CurrentStrip(metrics: d)),
                          if (left.isNotEmpty)
                            Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _dock(const Key('mixDockLeft'), left, d, free * .3)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Scrollbar(
                              controller: _scroll,
                              child: ListView.builder(
                                key: const Key('mixCentre'),
                                controller: _scroll,
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.only(bottom: 10),
                                itemExtent: d.extent,
                                itemCount: centre.length,
                                itemBuilder: (_, k) => _strip(centre[k], d),
                              ),
                            ),
                          ),
                          if (right.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _dock(const Key('mixDockRight'), right, d, free * .3)),
                          ],
                        ]),
                      ),
                    ),
                  ]),
                ),
                if (showPanel) ...[
                  Container(width: 1, color: p.gridLine),
                  SizedBox(
                    width: panel,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Expanded(child: EqPanel()),
                        Container(height: 1, color: p.gridLine),
                        const SizedBox(height: 10 * kFxSlotHeight + 34, child: FxSlotList()),
                      ],
                    ),
                  ),
                ],
              ],
            );
          }),
        ),
      ),
    );
  }
}
