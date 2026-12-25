import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/instruments.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../state/project_state.dart';
import '../../state/step_edit.dart';
import '../../theme/musian_theme.dart';
import '../controls/typing.dart';
import 'ghost_layer.dart';
import 'keyboard.dart';
import 'note_props_panel.dart';
import 'note_grid.dart';
import 'tool_dialogs.dart';
import 'tool_strip.dart';
import 'velocity_lane.dart';

const double _rulerHeight = 18;

/// FL-style Piano Roll window body for the selected channel. Its tool and
/// edit shortcuts only fire while it has focus (pointer down focuses it).
class PianoRollPanel extends ConsumerStatefulWidget {
  const PianoRollPanel({super.key});

  @override
  ConsumerState<PianoRollPanel> createState() => _PianoRollPanelState();
}

class _PianoRollPanelState extends ConsumerState<PianoRollPanel> {
  final _focus = FocusNode(debugLabel: 'pianoRoll');
  late final _steps = ref.read(stepEditProvider.notifier);

  @override
  void initState() {
    super.initState();
    _steps;
  }

  @override
  void dispose() {
    _focus.dispose();
    Future.microtask(_steps.off); // not while the tree is locked
    super.dispose();
  }

  void _preview(int channelId, int pitch) =>
      ref.read(engineProvider).previewNote(channelId, pitch, kDefaultVelocity);

  void _toggleHint(String name, bool on) =>
      ref.read(hintProvider.notifier).show('$name: ${on ? 'ligado (novas notas)' : 'desligado'}');

  KeyEventResult _key(ChannelModel ch, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (isTypingText) return KeyEventResult.ignored;
    // A tool dialog owns the notes while open (its preview): no edits, no
    // global shortcuts (Ctrl+Z…) until Aceitar/Cancelar.
    if (ref.read(noteToolDialogProvider) != null) return KeyEventResult.handled;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed;
    final bare = !ctrl && !kb.isAltPressed && !kb.isMetaPressed && !kb.isShiftPressed;
    final vn = ref.read(pianoRollViewProvider.notifier);
    final sel = ref.read(pianoRollViewProvider).selection;
    final rack = ref.read(channelRackProvider.notifier);
    final k = e.logicalKey;
    if (bare && e is KeyDownEvent) {
      final tools = {
        LogicalKeyboardKey.keyP: PianoTool.draw,
        LogicalKeyboardKey.keyB: PianoTool.paint,
        LogicalKeyboardKey.keyD: PianoTool.delete,
        LogicalKeyboardKey.keyT: PianoTool.mute,
        LogicalKeyboardKey.keyC: PianoTool.slice,
        LogicalKeyboardKey.keyE: PianoTool.select,
      };
      final t = tools[k];
      if (t != null) {
        vn.setTool(t);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyS) {
        vn.toggleSlideTool();
        _toggleHint('Slide', ref.read(pianoRollViewProvider).slideTool);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyO) {
        vn.togglePortaTool();
        _toggleHint('Porta', ref.read(pianoRollViewProvider).portaTool);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      if (sel.isEmpty || kb.isAltPressed || kb.isShiftPressed) return KeyEventResult.ignored;
      final next = transposeInView(ref.read(pianoRollViewProvider), ch.notes, sel,
          k == LogicalKeyboardKey.arrowUp ? 1 : -1, octave: ctrl);
      if (next == null) {
        ref.read(hintProvider.notifier).show('Fora do alcance do teclado');
      } else {
        rack.commitNotes(ch.id, ch.notes, next, label: 'Transpose notes');
      }
      return KeyEventResult.handled;
    }
    final alt = kb.isAltPressed && !ctrl && !kb.isMetaPressed && !kb.isShiftPressed;
    if (alt && e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.keyV) {
        vn.toggleGhosts();
        return KeyEventResult.handled;
      }
      final t = kToolAltKeys[k];
      if (t != null) {
        ref.read(noteToolDialogProvider.notifier).open(t);
        return KeyEventResult.handled;
      }
    }
    final ctrlOnly = ctrl && !kb.isAltPressed && !kb.isMetaPressed && !kb.isShiftPressed;
    if (bare && ref.read(stepEditProvider).on &&
        (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight)) {
      _steps.move(k == LogicalKeyboardKey.arrowRight ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (ctrlOnly && e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.keyE) {
        _steps.toggle();
        return KeyEventResult.handled;
      }
      final quick = {
        LogicalKeyboardKey.keyQ: NoteToolKind.quantize,
        LogicalKeyboardKey.keyU: NoteToolKind.chop,
        LogicalKeyboardKey.keyG: NoteToolKind.glue,
        LogicalKeyboardKey.keyL: NoteToolKind.articulate,
      }[k];
      if (quick != null) {
        applyQuickTool(ref, quick);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyC) {
        if (sel.isNotEmpty) {
          ref.read(noteClipboardProvider.notifier).copy([for (final n in ch.notes) if (sel.contains(n.id)) n]);
        }
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyV) {
        final (next, made) = ref.read(noteClipboardProvider.notifier).paste(ch.notes);
        if (made.isNotEmpty && rack.commitNotes(ch.id, ch.notes, next, label: 'Paste notes')) {
          vn.select(made);
        }
        return KeyEventResult.handled;
      }
    }
    if (ctrl && e is KeyDownEvent && k == LogicalKeyboardKey.keyA) {
      vn.select({for (final n in ch.notes) n.id});
      return KeyEventResult.handled;
    }
    if (ctrl && e is KeyDownEvent && k == LogicalKeyboardKey.keyB) {
      if (sel.isEmpty) return KeyEventResult.handled;
      final (next, made) = duplicateNotes(ch.notes, sel);
      if (rack.commitNotes(ch.id, ch.notes, next, label: 'Duplicate notes')) vn.select(made);
      return KeyEventResult.handled;
    }
    if (!ctrl && e is KeyDownEvent && k == LogicalKeyboardKey.delete) {
      if (sel.isNotEmpty) {
        rack.commitNotes(ch.id, ch.notes, [for (final n in ch.notes) if (!sel.contains(n.id)) n],
            label: 'Delete notes');
        vn.clearSelection();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final ch = ref.watch(selectedChannelModelProvider);
    if (ch == null) {
      return ColoredBox(
        key: const Key('prEmpty'),
        color: p.content,
        child: Center(
          child: Text('Selecione um canal no Channel Rack',
              style: TextStyle(fontSize: 12, color: p.textMuted)),
        ),
      );
    }
    final patternTicks = ch.steps.length * kStepTicks;
    final ghosts = ref.watch(pianoRollViewProvider.select((v) => v.ghosts));
    final dialog = ref.watch(noteToolDialogProvider);
    final props = ref.watch(pianoRollViewProvider.select((v) => v.propsNote));
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, e) => _key(ch, e),
      child: Listener(
        onPointerDown: (_) {
        if (dialog == null) _focus.requestFocus();
      },
        child: ColoredBox(
          color: p.content,
          child: Stack(
            children: [
              // While a tool dialog previews, the editing area ignores the pointer.
              Positioned.fill(child: AbsorbPointer(absorbing: dialog != null, child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PianoToolStrip(),
              SizedBox(
                height: _rulerHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(width: kPianoKeyboardWidth, color: p.panel),
                    Expanded(child: _Ruler(patternTicks: patternTicks)),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PianoKeyboard(names: padNamesOf(ch), onPreview: (pitch) => _preview(ch.id, pitch)),
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          NoteGrid(
                            channelId: ch.id,
                            notes: ch.notes,
                            patternTicks: patternTicks,
                            onPreview: (pitch) => _preview(ch.id, pitch),
                          ),
                          if (ghosts) const GhostLayer(),
                          const _StepCursor(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: kVelocityLaneHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      width: kPianoKeyboardWidth,
                      color: p.panel,
                      alignment: Alignment.center,
                      child: const LaneSelector(),
                    ),
                    Expanded(child: VelocityLane(channelId: ch.id, notes: ch.notes)),
                  ],
                ),
              ),
            ],
          ))),
              if (props != null && dialog == null)
                NotePropsPanel(key: ValueKey(('props', props)), channelId: ch.id, noteId: props),
              if (dialog != null) NoteToolDialog(key: ValueKey(dialog), kind: dialog),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the next step-edit note goes: its cell, one snap wide.
class _StepCursor extends ConsumerWidget {
  const _StepCursor();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stepEditProvider);
    if (!s.on) return const SizedBox();
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    final x = v.tickToX(s.tick);
    final snap = v.snap.ticks > 1 ? v.snap.ticks : kStepTicks;
    return IgnorePointer(
      child: ClipRect(
        child: Stack(children: [
          Positioned(
            key: const Key('prStepCursor'),
            left: x,
            top: 0,
            bottom: 0,
            width: v.tickToX(s.tick + snap) - x,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: .14),
                border: Border(left: BorderSide(color: p.accent, width: 2)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Bar numbers over the note grid (follows its horizontal scroll/zoom).
class _Ruler extends ConsumerWidget {
  const _Ruler({required this.patternTicks});
  final int patternTicks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    return GestureDetector(
      key: const Key('prRuler'),
      onTapDown: (d) {
        if (ref.read(stepEditProvider).on) {
          ref.read(stepEditProvider.notifier).moveTo(v.xToTick(d.localPosition.dx));
        }
      },
      child: ClipRect(child: CustomPaint(painter: _RulerPainter(v, p, patternTicks))),
    );
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter(this.v, this.p, this.patternTicks);
  final PianoRollView v;
  final MusianPalette p;
  final int patternTicks;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = p.panel);
    final barPx = v.pxPerBeat * 4;
    final first = math.max(0, (v.scrollX / barPx).floor());
    for (var b = first; b * barPx - v.scrollX <= size.width; b++) {
      final x = b * barPx - v.scrollX;
      canvas.drawLine(Offset(x, size.height * .4), Offset(x, size.height),
          Paint()..color = p.gridLine);
      final tp = TextPainter(
        text: TextSpan(text: '${b + 1}', style: TextStyle(fontSize: 10, color: p.textMuted)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x + 3, 1));
    }
    final endX = v.tickToX(patternTicks);
    canvas.drawRect(Rect.fromLTWH(0, size.height - 2, math.max(0, endX), 2),
        Paint()..color = p.accent);
  }

  @override
  bool shouldRepaint(_RulerPainter old) =>
      old.v != v || old.p != p || old.patternTicks != patternTicks;
}
