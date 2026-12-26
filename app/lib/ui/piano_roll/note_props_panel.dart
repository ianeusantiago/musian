import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/knob.dart';
import 'note_grid.dart' show noteGroupColor;
import 'velocity_lane.dart' show formatNoteProp;

/// Per-note properties panel (double-click a note): PAN, VEL, REL, MOD X,
/// MOD Y, FINE knobs (one undo step per knob gesture), Slide/Porta toggles,
/// the 16 color groups, and Start/Length steppers (one step each click).
class NotePropsPanel extends ConsumerStatefulWidget {
  const NotePropsPanel({super.key, required this.channelId, required this.noteId});
  final int channelId;
  final int noteId;

  @override
  ConsumerState<NotePropsPanel> createState() => _NotePropsPanelState();
}

class _NotePropsPanelState extends ConsumerState<NotePropsPanel> {
  final _focus = FocusNode(debugLabel: 'noteProps');
  Offset _pos = const Offset(80, 60);
  /// Notes before the current knob drag (pointer held); null otherwise.
  List<NoteModel>? _before;
  bool _pointerDown = false;
  late final ChannelRack _rackAtInit = ref.read(channelRackProvider.notifier);

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _tip(String s) => ref.read(hintProvider.notifier).tip(s);

  @override
  void dispose() {
    // Closed mid-drag: keep the live edit undoable (after the tree settles).
    final b = _before, rack = _rackAtInit, ch = widget.channelId;
    _before = null;
    if (b != null) {
      Future.microtask(() {
        final after = rack.byId(ch)?.notes;
        if (after != null && !identical(after, b)) rack.commitNotes(ch, b, after, label: 'Edit note properties');
      });
    }
    _focus.dispose();
    super.dispose();
  }

  List<NoteModel> get _notes => ref.read(selectedChannelModelProvider)?.notes ?? const [];

  void _close() => ref.read(pianoRollViewProvider.notifier).openProps(null);

  List<NoteModel> _with(List<NoteModel> ns, NoteModel Function(NoteModel) f) =>
      [for (final n in ns) n.id == widget.noteId ? f(n) : n];

  /// One undo step for a click.
  void _commit(NoteModel Function(NoteModel) f, {String label = 'Edit note properties'}) {
    final b = _notes;
    final old = b.firstWhere((n) => n.id == widget.noteId);
    final next = f(old);
    if (next.sameAs(old)) return;
    _rack.commitNotes(widget.channelId, b, _with(b, (_) => next), label: label);
  }

  void _knobDown() {
    _pointerDown = true;
    _before ??= _notes;
  }

  void _knobUp() {
    _pointerDown = false;
    final b = _before;
    _before = null;
    final after = _notes;
    if (b != null && !identical(b, after)) {
      _rack.commitNotes(widget.channelId, b, after, label: 'Edit note properties');
    }
  }

  Widget _knob(MusianPalette p, NoteModel n, NoteProp prop, String label) => Listener(
        onPointerDown: (_) => _knobDown(),
        onPointerUp: (_) => _knobUp(),
        onPointerCancel: (_) => _knobUp(),
        child: MouseRegion(
          onEnter: (_) => _tip('${formatNoteProp(prop, prop.get(n))}  |  Arraste: ajustar  |  Duplo clique: padrão'),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Knob(
              key: Key('npKnob-${prop.name}'),
              value: prop.get(n),
              min: prop.min,
              max: prop.max,
              defaultValue: prop.defaultValue,
              color: KnobColor.purple,
              size: 28,
              onChanged: (x) {
                if (_pointerDown) {
                  _rack.applyNotes(widget.channelId, _with(_notes, (m) => prop.set(m, x)));
                } else {
                  // Wheel / double-click reset: no gesture to wait for, one undo step now.
                  _commit((m) => prop.set(m, x));
                }
                _hint(formatNoteProp(prop, x));
              },
            ),
            const SizedBox(height: 3),
            Text(label,
                style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
          ]),
        ),
      );

  Widget _toggle(MusianPalette p, String key, String text, bool on, String hint, VoidCallback onTap) =>
      MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _tip(hint),
        child: GestureDetector(
          key: Key(key),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: on ? p.accent.withValues(alpha: .35) : p.content,
              border: Border.all(color: on ? p.accent : p.gridLine),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(text, style: TextStyle(fontSize: 10, color: p.text)),
          ),
        ),
      );

  Widget _stepper(MusianPalette p, String key, String label, int ticks, void Function(int dir) on) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 44, child: Text(label, style: TextStyle(fontSize: 10, color: p.textMuted))),
          _toggle(p, 'npDec-$key', '−', false, '$label: −1 passo', () => on(-1)),
          SizedBox(
            width: 52,
            child: Text(_fmtTicks(ticks),
                key: Key('npValue-$key'), textAlign: TextAlign.center, style: musianMono.copyWith(fontSize: 10, color: p.text)),
          ),
          _toggle(p, 'npInc-$key', '+', false, '$label: +1 passo', () => on(1)),
        ],
      );

  /// Bar:step:tick (1-based bar/step, PPQ 96).
  static String _fmtTicks(int t) => '${t ~/ (16 * kStepTicks) + 1}:${t ~/ kStepTicks % 16 + 1}:${t % kStepTicks}';

  @override
  void initState() {
    super.initState();
    _rackAtInit; // cached for dispose (ref is unusable there)
    // Autofocus would leave the keyboard with the Piano Roll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final n = _notes.where((x) => x.id == widget.noteId).firstOrNull;
    if (n == null) {
      // The note went away (undo, delete): close.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close();
      });
      return const SizedBox.shrink();
    }
    return Positioned(
      left: _pos.dx,
      top: _pos.dy,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.escape || e.logicalKey == LogicalKeyboardKey.enter)) {
            _close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (_) => _focus.requestFocus(),
          child: Container(
            key: const Key('notePropsPanel'),
            width: 300,
            decoration: BoxDecoration(
              color: p.panel,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.gridLine),
              boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 14, offset: Offset(0, 4))],
            ),
            child: DefaultTextStyle(
              style: TextStyle(fontSize: 11, color: p.text),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GestureDetector(
                    onPanUpdate: (d) => setState(() => _pos = Offset(math.max(0, _pos.dx + d.delta.dx), math.max(0, _pos.dy + d.delta.dy))),
                    child: Container(
                      height: 22,
                      padding: const EdgeInsets.only(left: 8),
                      color: p.contentAlt,
                      child: Row(children: [
                        Expanded(child: Text('Propriedades da nota — ${noteName(n.pitch)}', style: TextStyle(fontSize: 11, color: p.text))),
                        _toggle(p, 'npClose', '×', false, 'Fechar (Esc)', _close),
                        const SizedBox(width: 2),
                      ]),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _knob(p, n, NoteProp.pan, 'PAN'),
                        _knob(p, n, NoteProp.velocity, 'VEL'),
                        _knob(p, n, NoteProp.release, 'REL'),
                        _knob(p, n, NoteProp.modX, 'MOD X'),
                        _knob(p, n, NoteProp.modY, 'MOD Y'),
                        _knob(p, n, NoteProp.fine, 'FINE'),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(children: [
                      _toggle(p, 'npSlide', 'Slide', n.slide,
                          'Slide: desliza a afinação das notas que soam (mesmo grupo de cor) até esta; não toca nota nova. Só a afinação desliza (pan/mod não).',
                          () => _commit((m) => m.copyWith(slide: !m.slide))),
                      const SizedBox(width: 6),
                      _toggle(p, 'npPorta', 'Porta', n.porta, 'Porta: desliza a partir da nota anterior (tempo de slide do canal)',
                          () => _commit((m) => m.copyWith(porta: !m.porta))),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Wrap(spacing: 3, runSpacing: 3, children: [
                      for (var g = 0; g < kNoteColors; g++)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          onEnter: (_) => _tip('Grupo de cor ${g + 1} (slides só afetam o mesmo grupo)'),
                          child: GestureDetector(
                            key: Key('npColor-$g'),
                            onTap: () => _commit((m) => m.copyWith(color: g)),
                            child: Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                color: noteGroupColor(p, g),
                                border: Border.all(color: n.color == g ? p.text : p.gridLine, width: n.color == g ? 2 : 1),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      _stepper(p, 'start', 'Início', n.start,
                          (d) => _commit((m) => m.copyWith(start: math.max(0, m.start + d * kStepTicks)))),
                      const SizedBox(height: 4),
                      _stepper(p, 'length', 'Duração', n.length,
                          (d) => _commit((m) => m.copyWith(length: math.max(1, m.length + d * kStepTicks)))),
                    ]),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
