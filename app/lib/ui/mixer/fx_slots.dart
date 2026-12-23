import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/browser_drag.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/plugin_catalog.dart';
import '../../theme/musian_theme.dart';
import '../browser/browser_tree.dart' show loadPreset;
import '../fx/fx_knob.dart';
import '../windows/window_manager.dart';
import 'slot_menu.dart';

const double kFxSlotHeight = 20;

/// Effect slots of the selected insert (under the EQ, FL-style): the
/// insert-wide switch, then [kFxSlots] slots top → bottom.
class FxSlotList extends ConsumerWidget {
  const FxSlotList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final sel = ref.watch(selectedInsertProvider);
    final m = ref.watch(mixerProvider)[sel];
    return Container(
      color: p.panel,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Efeitos – ${m.name}', style: TextStyle(fontSize: 11, color: p.text)),
              ),
              MouseRegion(
                onEnter: (_) =>
                    ref.read(hintProvider.notifier).show('Liga/desliga todos os efeitos do insert'),
                onExit: (_) => ref.read(hintProvider.notifier).clear(),
                child: GestureDetector(
                  key: const Key('fxSlotsOn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => ref.read(mixerProvider.notifier).toggleSlotsOn(sel),
                  child: _Led(on: m.slotsOn, p: p, size: 10),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListView(
              children: [
                for (var k = 0; k < kFxSlots; k++)
                  DragTarget<BrowserDrag>(
                    key: Key('fxDrop$k'),
                    onWillAcceptWithDetails: (d) => switch (d.data) {
                      PluginDrag(:final plugin) => plugin.isEffect,
                      final PresetDrag x => x.kind == PresetKind.effect,
                      SampleDrag() => false,
                    },
                    onAcceptWithDetails: (d) {
                      if (d.data case PluginDrag(:final plugin)) {
                        ref.read(pluginActionsProvider).insertEffect(plugin, insert: sel, slot: k);
                      } else if (d.data case PresetDrag(:final path)) {
                        loadPreset(ref, path, insert: sel, slot: k);
                      }
                    },
                    builder: (context, over, _) => ColoredBox(
                      color: over.isEmpty ? Colors.transparent : p.accent.withValues(alpha: .3),
                      child: _SlotRow(key: ValueKey('fx-$sel-$k'), insert: sel, slot: k, fx: m.slots[k]),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Led extends StatelessWidget {
  const _Led({required this.on, required this.p, this.size = 8});
  final bool on;
  final MusianPalette p;
  final double size;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(3),
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? p.ledOn : p.ledOff,
        border: Border.all(color: p.gridLine),
      ),
    ),
  );
}

class _SlotRow extends ConsumerStatefulWidget {
  const _SlotRow({super.key, required this.insert, required this.slot, required this.fx});
  final int insert, slot;
  final FxSlot fx;

  @override
  ConsumerState<_SlotRow> createState() => _SlotRowState();
}

class _SlotRowState extends ConsumerState<_SlotRow> {
  final _picker = MenuController();
  final _menu = MenuController();
  final _ctl = TextEditingController();
  final _focus = FocusNode(debugLabel: 'fxName');
  bool _editing = false;
  SlotDrag? _drag; // of this slot
  double _dragDy = 0;
  bool _wheeling = false; // Shift+wheel since the mouse came in

  Mixer get _mx => ref.read(mixerProvider.notifier);
  int get _i => widget.insert;
  int get _k => widget.slot;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _finish(true);
    });
  }

  late final _drop = ref.read(fxSlotDragProvider.notifier);

  @override
  void dispose() {
    _drag?.cancelLater(); // a drag cut short moves nothing
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  int get _dragTo => (_k + _dragDy / kFxSlotHeight).round().clamp(0, kFxSlots - 1);

  void _dragStart() {
    _dragDy = 0;
    final drop = _drop;
    _drag = _mx.beginSlotDrag(_i, _k, () => drop.set(null));
  }

  void _dragBy(double dy) {
    if (!(_drag?.active ?? false)) return;
    _dragDy += dy;
    _drop.set((from: _k, to: _dragTo));
  }

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  void _openPicker() {
    _menu.close();
    _picker.open();
  }

  void _openWindow() => ref.read(windowManagerProvider.notifier)
      .openEffect(_i, _k, size: widget.fx.spec?.windowSize ?? kFxWindowSize);

  void _startRename() {
    _ctl.text = widget.fx.displayName;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _finish(bool ok) {
    if (!_editing) return;
    setState(() => _editing = false);
    if (ok) _mx.renameFx(_i, _k, _ctl.text.trim());
  }

  void _move(int dir) {
    final to = _k + dir;
    if (to >= 0 && to < kFxSlots) _mx.moveFx(_i, _k, to);
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !HardwareKeyboard.instance.isShiftPressed) return;
    final dy = e.scrollDelta.dy != 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
    if (dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      _mx.nudgeSlot(_i, _k, dy < 0 ? -1 : 1, join: _wheeling);
      _wheeling = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final fx = widget.fx;
    final drag = ref.watch(fxSlotDragProvider);
    final style = TextStyle(fontSize: 11, color: fx.isEmpty ? p.textMuted : p.text);

    final picker = MenuAnchor(
      controller: _picker,
      menuChildren: [
        MenuItemButton(
          key: Key('fxPick0-$_k'),
          onPressed: () => _mx.setFx(_i, _k, 0),
          child: const Text('Nenhum'),
        ),
        for (final (n, cat) in kFxCategories.indexed) ...[
          Padding(
            key: Key('fxCat$n-$_k'),
            padding: const EdgeInsets.fromLTRB(10, 5, 10, 2),
            child: Text(
              cat.name,
              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: p.textMuted),
            ),
          ),
          for (final t in kFxTypes)
            if (cat.ids.contains(t.id))
              MenuItemButton(
                key: Key('fxPick${t.id}-$_k'),
                onPressed: () => _mx.setFx(_i, _k, t.id),
                child: Text(t.name),
              ),
        ],
      ],
      child: GestureDetector(
        key: Key('fxArrow$_k'),
        behavior: HitTestBehavior.opaque,
        onTap: _openPicker,
        child: SizedBox(
          width: 14,
          height: kFxSlotHeight,
          child: Icon(Icons.arrow_right, size: 14, color: p.textMuted),
        ),
      ),
    );

    final name = _editing
        ? CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false)},
            child: EditableText(
              key: Key('fxNameField$_k'),
              controller: _ctl,
              focusNode: _focus,
              style: style,
              cursorColor: p.accent,
              backgroundCursorColor: Colors.transparent,
              selectionColor: p.accent.withValues(alpha: .35),
              maxLines: 1,
              onSubmitted: (_) => _finish(true),
            ),
          )
        : Text(
            fx.isEmpty ? '(vazio)' : fx.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          );

    final body = MenuAnchor(
      controller: _menu,
      menuChildren: slotMenuItems(context, ref,
          insert: _i, slot: _k, onReplace: _openPicker, onRename: _startRename, onMove: _move),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _hint(
          fx.isEmpty
              ? 'Clique: escolher efeito  |  Botão direito: menu'
              : 'Duplo clique: abrir  |  Botão direito: menu  |  Arraste ou Shift+roda: mover',
        ),
        onExit: (_) {
          _wheeling = false;
          _unhint();
        },
        child: Listener(
          onPointerSignal: _wheel,
          child: GestureDetector(
            key: Key('fxSlot$_k'),
            behavior: HitTestBehavior.opaque,
            onTap: fx.isEmpty ? _openPicker : null,
            onDoubleTap: fx.isEmpty ? null : _openWindow,
            dragStartBehavior: DragStartBehavior.down, // counts from the press
            onVerticalDragStart: fx.isEmpty ? null : (_) => _dragStart(),
            onVerticalDragUpdate: fx.isEmpty ? null : (d) => _dragBy(d.delta.dy),
            onVerticalDragEnd: fx.isEmpty ? null : (_) => _drag?.drop(_dragTo),
            onVerticalDragCancel: fx.isEmpty ? null : () => _drag?.cancel(),
            onSecondaryTapUp: (d) {
              _picker.close();
              _menu.open(position: d.localPosition);
            },
            child: Container(
              height: kFxSlotHeight - 2,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: drag?.from == _k ? p.gridLine : p.contentAlt,
                border: Border.all(color: drag != null && drag.to == _k && drag.from != _k ? p.accent : p.gridLine),
                borderRadius: BorderRadius.circular(2),
              ),
              child: fx.colorIndex == null && !fx.onB
                  ? name
                  : Row(children: [
                      if (fx.colorIndex case final c?)
                        Container(
                            key: Key('fxColorBar$_k'),
                            width: 3,
                            height: 12,
                            margin: const EdgeInsets.only(right: 4),
                            color: p.trackStrip[c % p.trackStrip.length]),
                      Expanded(child: name),
                      if (fx.onB)
                        Text('B', key: Key('fxOnB$_k'), style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: p.accent)),
                    ]),
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      height: kFxSlotHeight,
      child: Row(
        children: [
          picker,
          Expanded(child: body),
          const SizedBox(width: 4),
          if (fx.isEmpty)
            const SizedBox(width: 28)
          else ...[
            FxParamKnob(insert: _i, slot: _k, param: kFxMixParam, size: 14, knobKey: Key('fxMix$_k')),
            GestureDetector(
              key: Key('fxLed$_k'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _mx.toggleFxEnabled(_i, _k),
              child: _Led(on: fx.enabled, p: p),
            ),
          ],
        ],
      ),
    );
  }
}
