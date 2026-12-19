import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../theme/musian_theme.dart';
import 'eq_panel.dart';
import 'fx_slots.dart';
import 'insert_strip.dart';

/// F9 Mixer (FL "Wide" layout): Master + Insert 1..32 in a horizontal
/// scroll, EQ of the selected insert docked on the right.
/// Keys (Mixer focused, not typing): F2 rename, Ctrl+L route the selected
/// Channel Rack channel to the selected insert.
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

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || _typing) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed && !kb.isAltPressed && !kb.isShiftPressed;
    if (e.logicalKey == LogicalKeyboardKey.f2 && !kb.isControlPressed) {
      setState(() => _editing = ref.read(selectedInsertProvider));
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
    final inserts = ref.watch(mixerProvider);
    final sel = ref.watch(selectedInsertProvider);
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
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final m in inserts) ...[
                          InsertStrip(
                            insert: m,
                            selected: m.index == sel,
                            editing: _editing == m.index,
                            onSelect: () =>
                                ref.read(selectedInsertProvider.notifier).select(m.index),
                            onStartRename: () => setState(() => _editing = m.index),
                            onRenameDone: (name) => _renameDone(m.index, name),
                            source: sel != 0 && m.index != sel ? inserts[sel] : null,
                          ),
                          if (m.index == 0) const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Container(width: 1, color: p.gridLine),
              SizedBox(
                width: 300,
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
          ),
        ),
      ),
    );
  }
}
