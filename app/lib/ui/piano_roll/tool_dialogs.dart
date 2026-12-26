import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/note_tools.dart';
import '../../state/notes.dart';
import '../../state/patterns.dart';
import '../../state/piano_roll_view.dart';
import '../../state/tool_preview.dart';
import '../../theme/musian_theme.dart';

/// Piano Roll Tools menu entries (FL order). [shortcut] is the Alt letter
/// opening the dialog; glue has no dialog (Ctrl+G).
enum NoteToolKind {
  quantize('Quantizar', 'Q'),
  chop('Picotar', 'U'),
  glue('Juntar notas', null),
  articulate('Articular', 'L'),
  strum('Strum', 'S'),
  arpeggiate('Arpejar', 'A'),
  flam('Flam', 'F'),
  claw('Claw machine', 'W'),
  limit('Limitar', 'K'),
  flip('Inverter', 'Y'),
  randomize('Aleatorizar', 'R'),
  scaleLevels('Escalar níveis', 'X'),
  lfo('LFO', 'O');

  const NoteToolKind(this.label, this.shortcut);
  final String label;
  final String? shortcut;
  bool get hasDialog => shortcut != null;
}

/// Alt+letter → tool (logical keys, like the Ctrl shortcuts).
final kToolAltKeys = <LogicalKeyboardKey, NoteToolKind>{
  LogicalKeyboardKey.keyQ: NoteToolKind.quantize,
  LogicalKeyboardKey.keyU: NoteToolKind.chop,
  LogicalKeyboardKey.keyL: NoteToolKind.articulate,
  LogicalKeyboardKey.keyS: NoteToolKind.strum,
  LogicalKeyboardKey.keyA: NoteToolKind.arpeggiate,
  LogicalKeyboardKey.keyF: NoteToolKind.flam,
  LogicalKeyboardKey.keyW: NoteToolKind.claw,
  LogicalKeyboardKey.keyK: NoteToolKind.limit,
  LogicalKeyboardKey.keyY: NoteToolKind.flip,
  LogicalKeyboardKey.keyR: NoteToolKind.randomize,
  LogicalKeyboardKey.keyX: NoteToolKind.scaleLevels,
  LogicalKeyboardKey.keyO: NoteToolKind.lfo,
};

/// One dialog control: a number (with −/+ and drag) or a row of choices.
class ToolField {
  const ToolField.number(this.key, this.label, this.min, this.max, this.def,
      {this.step = 1, this.unit = ''})
      : options = const [];
  const ToolField.choice(this.key, this.label, this.options, {this.def = 0})
      : min = 0,
        max = 0,
        step = 1,
        unit = '';
  final String key, label, unit;
  final double min, max, step, def;
  final List<String> options;
  bool get isChoice => options.isNotEmpty;
}

const _no = ['Não', 'Sim'];
const kArpRates = [12, 24, 48, 96, 192];
const kChopChoices = ['Grade', '1/2', '1/4', '1/8', '1/16', '1/8 T', '1/16 T'];

List<ToolField> toolFields(NoteToolKind k) => switch (k) {
      NoteToolKind.quantize => const [
          ToolField.number('start', 'Início', 0, 100, 100, step: 5, unit: '%'),
          ToolField.number('length', 'Duração', 0, 100, 100, step: 5, unit: '%'),
          ToolField.choice('startOnly', 'Só início', _no),
        ],
      NoteToolKind.chop => const [
          ToolField.choice('preset', 'Pedaço', kChopChoices),
          ToolField.number('steps', 'Passos da grade', 1, 16, 1),
        ],
      NoteToolKind.glue => const [],
      NoteToolKind.articulate => const [
          ToolField.choice('mode', 'Modo', ['Legato', 'Fração', 'Staccato']),
          ToolField.number('fraction', 'Fração', 10, 200, 100, step: 5, unit: '%'),
        ],
      NoteToolKind.strum => const [
          ToolField.number('time', 'Tempo', 0, 100, 50, step: 5, unit: '% passo'),
          ToolField.choice('direction', 'Direção', ['Cima', 'Baixo', 'Alternado']),
          ToolField.number('curve', 'Curva vel.', -100, 100, 0, step: 10, unit: '%'),
        ],
      NoteToolKind.arpeggiate => const [
          ToolField.choice('rate', 'Taxa', ['1/32', '1/16', '1/8', '1/4', '1/2'], def: 1),
          ToolField.choice('pattern', 'Padrão', ['Cima', 'Baixo', 'Cima-baixo', 'Aleatório']),
          ToolField.number('gate', 'Gate', 10, 100, 100, step: 5, unit: '%'),
          ToolField.number('octaves', 'Oitavas', 1, 4, 1),
          ToolField.number('seed', 'Semente', 0, 9999, 0),
        ],
      NoteToolKind.flam => const [
          ToolField.number('offset', 'Deslocamento', 1, 48, 6, unit: ' ticks'),
          ToolField.number('velocity', 'Velocidade', 10, 100, 50, step: 5, unit: '%'),
        ],
      NoteToolKind.claw => const [
          ToolField.number('every', 'A cada N', 2, 8, 2),
          ToolField.number('slice', 'Fatia (passos)', 1, 16, 1),
        ],
      NoteToolKind.limit => const [
          ToolField.number('low', 'Mínima', 0, 127, 48),
          ToolField.number('high', 'Máxima', 0, 127, 72),
          ToolField.choice('inScale', 'Na escala', _no),
        ],
      NoteToolKind.flip => const [
          ToolField.choice('axis', 'Eixo', ['Horizontal', 'Vertical']),
          ToolField.choice('pivotMode', 'Pivô', ['Centro', 'Nota']),
          ToolField.number('pivot', 'Nota pivô', 0, 127, 72),
        ],
      NoteToolKind.randomize => const [
          ToolField.choice('mode', 'Modo', ['Gerar', 'Variar']),
          ToolField.number('seed', 'Semente', 0, 9999, 0),
          ToolField.number('density', 'Densidade', 0, 100, 50, step: 5, unit: '%'),
          ToolField.number('low', 'Nota mín.', 0, 127, 60),
          ToolField.number('high', 'Nota máx.', 0, 127, 72),
          ToolField.choice('scaleOnly', 'Só escala', _no),
          ToolField.number('minLen', 'Duração mín.', 1, 16, 1, unit: ' passos'),
          ToolField.number('maxLen', 'Duração máx.', 1, 16, 1, unit: ' passos'),
          ToolField.number('minVel', 'Vel. mín.', 0, 100, 50, step: 5, unit: '%'),
          ToolField.number('maxVel', 'Vel. máx.', 0, 100, 100, step: 5, unit: '%'),
          ToolField.number('velVar', 'Variar vel. ±', 0, 100, 20, step: 5, unit: '%'),
          ToolField.number('startVar', 'Variar início ±', 0, 48, 0, unit: ' ticks'),
        ],
      NoteToolKind.scaleLevels => const [
          ToolField.number('factor', 'Fator', 0, 200, 100, step: 10, unit: '%'),
          ToolField.number('center', 'Centro', 0, 100, 50, step: 5, unit: '%'),
          ToolField.number('offset', 'Deslocamento', -100, 100, 0, step: 5, unit: '%'),
        ],
      NoteToolKind.lfo => const [
          ToolField.choice('wave', 'Onda', ['Seno', 'Triângulo', 'Quadrada', 'Serra']),
          ToolField.number('period', 'Período', 1, 64, 4, unit: ' passos'),
          ToolField.number('amount', 'Quantidade', 0, 100, 50, step: 5, unit: '%'),
          ToolField.number('offset', 'Deslocamento', 0, 100, 50, step: 5, unit: '%'),
          ToolField.number('phase', 'Fase', 0, 100, 0, step: 5, unit: '%'),
        ],
    };

Map<String, double> defaultToolValues(NoteToolKind k) => {for (final f in toolFields(k)) f.key: f.def};

/// Grid for quantize/chop: the toolbar snap (none → 1 step).
int toolGridTicks(PianoRollView v) => v.snap.ticks <= 1 ? kStepTicks : v.snap.ticks;

/// Runs tool [k] on [notes] (selection [sel], empty = all) with dialog
/// [values]; returns the input instance when nothing changes.
List<NoteModel> runNoteTool(NoteToolKind k, List<NoteModel> notes, Set<int> sel,
    Map<String, double> values, PianoRollView v) {
  double d(String key) => values[key] ?? toolFields(k).firstWhere((f) => f.key == key).def;
  int i(String key) => d(key).round();
  double pc(String key) => d(key) / 100;
  final grid = toolGridTicks(v);
  return switch (k) {
    NoteToolKind.quantize => quantize(notes, sel, QuantizeParams(
        gridTicks: grid, startStrength: pc('start'), lengthStrength: pc('length'),
        startOnly: i('startOnly') == 1)),
    NoteToolKind.chop => chop(notes, sel, ChopParams(
        pieceTicks: i('preset') == 0
            ? grid * i('steps')
            : ChopParams.presets[kChopChoices[i('preset')]]!)),
    NoteToolKind.glue => glue(notes, sel),
    NoteToolKind.articulate => articulate(notes, sel, ArticulateParams(
        mode: ArticulateMode.values[i('mode')], fraction: pc('fraction'))),
    NoteToolKind.strum => strum(notes, sel, StrumParams(
        timeSteps: pc('time'), direction: StrumDirection.values[i('direction')],
        velocityCurve: pc('curve'))),
    NoteToolKind.arpeggiate => arpeggiate(notes, sel, ArpParams(
        rateTicks: kArpRates[i('rate')], pattern: ArpPattern.values[i('pattern')],
        gate: pc('gate'), octaves: i('octaves'), seed: i('seed'))),
    NoteToolKind.flam => flam(notes, sel, FlamParams(
        offsetTicks: i('offset'), velocityFactor: pc('velocity'))),
    NoteToolKind.claw => claw(notes, sel, ClawParams(everyN: i('every'), sliceSteps: i('slice'))),
    NoteToolKind.limit => limit(notes, sel, LimitParams(
        low: i('low'), high: i('high'), inScale: i('inScale') == 1, root: v.scaleRoot,
        scale: v.scale)),
    NoteToolKind.flip => flip(notes, sel, FlipParams(
        axis: FlipAxis.values[i('axis')], pivot: i('pivotMode') == 1 ? i('pivot') : null)),
    NoteToolKind.randomize => randomize(notes, sel, RandomizeParams(
        mode: RandomizeMode.values[i('mode')], seed: i('seed'), density: pc('density'),
        lowPitch: i('low'), highPitch: i('high'), scaleOnly: i('scaleOnly') == 1,
        root: v.scaleRoot, scale: v.scale, minLengthSteps: i('minLen'),
        maxLengthSteps: i('maxLen'), minVelocity: pc('minVel'), maxVelocity: pc('maxVel'),
        velocityVariation: pc('velVar'), startVariationTicks: i('startVar'))),
    NoteToolKind.scaleLevels => scaleLevels(notes, sel, ScaleLevelsParams(
        factor: pc('factor'), center: pc('center'), offset: pc('offset'))),
    NoteToolKind.lfo => lfo(notes, sel, LfoParams(
        wave: LfoWave.values[i('wave')], periodSteps: d('period'), amount: pc('amount'),
        offset: pc('offset'), phase: pc('phase'))),
  };
}

/// Quick actions (no dialog): Ctrl+Q quantize, Ctrl+U chop at the grid,
/// Ctrl+G glue, Ctrl+L legato.
const kQuickTools = [NoteToolKind.quantize, NoteToolKind.chop, NoteToolKind.glue, NoteToolKind.articulate];

/// Applies [k] with its defaults to the selected channel as one undo step
/// (none when nothing changes). Notes past the pattern end are kept, dimmed,
/// exactly like drawn ones (the pattern never auto-extends).
bool applyQuickTool(WidgetRef ref, NoteToolKind k) {
  final ch = ref.read(selectedChannelModelProvider);
  if (ch == null) return false;
  final v = ref.read(pianoRollViewProvider);
  final next = runNoteTool(k, ch.notes, v.selection, defaultToolValues(k), v);
  if (identical(next, ch.notes)) {
    ref.read(hintProvider.notifier).show('${k.label}: nada a mudar');
    return false;
  }
  final ok = ref.read(channelRackProvider.notifier).commitNotes(ch.id, ch.notes, next, label: k.label);
  if (ok) _pruneSelection(ref, next);
  return ok;
}

void _pruneSelection(WidgetRef ref, List<NoteModel> notes) {
  final ids = {for (final n in notes) n.id};
  final v = ref.read(pianoRollViewProvider);
  final sel = v.selection.where(ids.contains).toSet();
  if (sel.length != v.selection.length) ref.read(pianoRollViewProvider.notifier).select(sel);
}

/// The open tool dialog (one at a time), or null.
class NoteToolDialogState extends Notifier<NoteToolKind?> {
  @override
  NoteToolKind? build() => null;
  /// Opens [k]'s dialog; ignored while another one is open (Aceitar or
  /// Cancelar it first, so previews never stack).
  bool open(NoteToolKind k) {
    if (!k.hasDialog || state != null) return false;
    state = k;
    return true;
  }

  void close() => state = null;
}

final noteToolDialogProvider =
    NotifierProvider<NoteToolDialogState, NoteToolKind?>(NoteToolDialogState.new);

/// Small floating desktop window with the tool's controls. Changes preview
/// live (no history); Aceitar records one undo step, Cancelar/Esc restores.
/// Any outside change (undo, pattern switch, channel delete) closes it.
class NoteToolDialog extends ConsumerStatefulWidget {
  const NoteToolDialog({super.key, required this.kind});
  final NoteToolKind kind;

  @override
  ConsumerState<NoteToolDialog> createState() => _NoteToolDialogState();
}

class _NoteToolDialogState extends ConsumerState<NoteToolDialog> {
  final _focus = FocusNode(debugLabel: 'toolDialog');
  late final int _channel;
  late final int _pattern;
  late final List<NoteModel> _before;
  late final Set<int> _sel;
  late Map<String, double> _values = defaultToolValues(widget.kind);
  List<NoteModel>? _preview;
  List<NoteModel>? _expected;
  bool _done = false;
  Offset _pos = const Offset(80, 40);

  @override
  void initState() {
    super.initState();
    final ch = ref.read(selectedChannelModelProvider)!;
    _channel = ch.id;
    _pattern = ref.read(patternsProvider).current;
    _before = ch.notes;
    _expected = ch.notes;
    _sel = ref.read(pianoRollViewProvider).selection;
    _rack = ref.read(channelRackProvider.notifier);
    _dialogs = ref.read(noteToolDialogProvider.notifier);
    _previewN = ref.read(toolPreviewProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      _apply();
    });
  }

  late final ChannelRack _rack;
  late final NoteToolDialogState _dialogs;
  late final ToolPreview _previewN;

  @override
  void dispose() {
    // Unmounted while open (e.g. the Piano Roll closed): drop the preview.
    if (!_done) {
      final rack = _rack, dialogs = _dialogs, preview = _previewN, before = _before, expected = _expected, id = _channel;
      Future.microtask(() {
        if (identical(rack.byId(id)?.notes, expected)) rack.applyNotes(id, before);
        preview.end();
        dialogs.close();
      });
    }
    _focus.dispose();
    super.dispose();
  }

  void _apply() {
    if (_done) return;
    final next = runNoteTool(widget.kind, _before, _sel, _values, ref.read(pianoRollViewProvider));
    final target = identical(next, _before) ? _before : next;
    _preview = identical(target, _before) ? null : target;
    ref.read(toolPreviewProvider.notifier).begin((channel: _channel, pattern: _pattern, before: _before));
    ref.read(channelRackProvider.notifier).applyNotes(_channel, target, pattern: _pattern);
    _expected = ref.read(channelRackProvider.notifier).byId(_channel)?.notes;
  }

  void _set(String key, double v) {
    setState(() => _values = {..._values, key: v});
    _apply();
  }

  void _close() {
    _done = true;
    ref.read(toolPreviewProvider.notifier).end();
    ref.read(noteToolDialogProvider.notifier).close();
  }

  void _accept() {
    final rack = ref.read(channelRackProvider.notifier);
    final p = _preview;
    _done = true;
    if (p != null) {
      if (rack.commitNotes(_channel, _before, p, label: widget.kind.label)) _pruneSelection(ref, p);
    }
    _close();
  }

  void _cancel() {
    _done = true;
    ref.read(channelRackProvider.notifier).applyNotes(_channel, _before, pattern: _pattern);
    _close();
  }

  void _external() {
    if (_done) return;
    _done = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Pattern/channel switch: the preview is still ours, drop it. After an
      // undo/recording the notes were replaced already: leave them.
      final live = ref.read(patternsProvider).byId(_pattern)?.dataFor(_channel).notes;
      if (identical(live, _expected)) {
        ref.read(channelRackProvider.notifier).applyNotes(_channel, _before, pattern: _pattern);
      }
      ref.read(toolPreviewProvider.notifier).end();
      ref.read(noteToolDialogProvider.notifier).close();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(selectedChannelModelProvider, (_, next) {
      if (next == null || next.id != _channel || !identical(next.notes, _expected)) _external();
    });
    ref.listen(patternsProvider.select((s) => s.current), (_, next) {
      if (next != _pattern) _external();
    });
    final p = Theme.of(context).extension<MusianPalette>()!;
    final fields = toolFields(widget.kind);
    return Positioned(
      left: _pos.dx,
      top: _pos.dy,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
            _cancel();
            return KeyEventResult.handled;
          }
          if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.enter) {
            _accept();
            return KeyEventResult.handled;
          }
          // Ctrl+Z / Ctrl+Y = Cancelar (never the global undo of a preview).
          final kz = e.logicalKey == LogicalKeyboardKey.keyZ || e.logicalKey == LogicalKeyboardKey.keyY;
          if (e is KeyDownEvent && kz && HardwareKeyboard.instance.isControlPressed) {
            _cancel();
          }
          // Every other key stops here: Piano Roll / shell shortcuts would edit
          // the preview (the dialog has no text fields).
          return KeyEventResult.handled;
        },
        child: Listener(
          onPointerDown: (_) => _focus.requestFocus(),
          child: Container(
            key: Key('toolDialog-${widget.kind.name}'),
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
                    onPanUpdate: (d) => setState(() => _pos += d.delta),
                    child: Container(
                      height: 22,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      alignment: Alignment.centerLeft,
                      decoration: BoxDecoration(
                        color: p.contentAlt,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                      ),
                      child: Text('${widget.kind.label} (Alt+${widget.kind.shortcut})',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 300),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final f in fields)
                            f.isChoice
                                ? _ChoiceRow(field: f, value: _values[f.key]!.round(), onChanged: (i) => _set(f.key, i.toDouble()))
                                : _NumberRow(field: f, value: _values[f.key]!, onChanged: (x) => _set(f.key, x)),
                          if (fields.any((f) => f.key == 'seed'))
                            Align(
                              alignment: Alignment.centerRight,
                              child: _FlatButton(
                                key: const Key('tdReroll'),
                                label: 'Sortear de novo',
                                onTap: () => _set('seed', (_values['seed']! + 1) % 10000),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _FlatButton(key: const Key('tdAccept'), label: 'Aceitar', primary: true, onTap: _accept),
                        const SizedBox(width: 6),
                        _FlatButton(key: const Key('tdCancel'), label: 'Cancelar', onTap: _cancel),
                      ],
                    ),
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

class _NumberRow extends StatelessWidget {
  const _NumberRow({required this.field, required this.value, required this.onChanged});
  final ToolField field;
  final double value;
  final ValueChanged<double> onChanged;

  void _to(double x) {
    final c = x.clamp(field.min, field.max).toDouble();
    if (c != value) onChanged(c);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final f = field;
    final frac = f.max == f.min ? 0.0 : (value - f.min) / (f.max - f.min);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(width: 92, child: Text(f.label, style: TextStyle(color: p.textMuted))),
          _FlatButton(key: Key('tdDec-${f.key}'), label: '−', onTap: () => _to(value - f.step)),
          const SizedBox(width: 4),
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) => GestureDetector(
                key: Key('tdField-${f.key}'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) {
                  final x = f.min + (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0) * (f.max - f.min);
                  _to((x / f.step).round() * f.step);
                },
                child: Container(
                  height: 18,
                  decoration: BoxDecoration(
                    color: p.content,
                    border: Border.all(color: p.gridLine),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Stack(
                    children: [
                      FractionallySizedBox(
                        widthFactor: frac.clamp(0.0, 1.0),
                        child: Container(color: p.accent.withValues(alpha: .35)),
                      ),
                      Center(
                        child: Text('${value.round()}${f.unit}',
                            style: TextStyle(fontSize: 10, color: p.text)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _FlatButton(key: Key('tdInc-${f.key}'), label: '+', onTap: () => _to(value + f.step)),
        ],
      ),
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.field, required this.value, required this.onChanged});
  final ToolField field;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 92, child: Text(field.label, style: TextStyle(color: p.textMuted))),
          Expanded(
            child: Wrap(
              spacing: 3,
              runSpacing: 3,
              children: [
                for (var i = 0; i < field.options.length; i++)
                  _FlatButton(
                    key: Key('tdChoice-${field.key}-$i'),
                    label: field.options[i],
                    primary: i == value,
                    onTap: () => onChanged(i),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FlatButton extends StatefulWidget {
  const _FlatButton({super.key, required this.label, required this.onTap, this.primary = false});
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  State<_FlatButton> createState() => _FlatButtonState();
}

class _FlatButtonState extends State<_FlatButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final bg = widget.primary ? p.accent : (_hover ? p.gridLine : p.content);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 18),
          height: 18,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: p.gridLine),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Text(widget.label,
              style: TextStyle(
                  fontSize: 10,
                  color: widget.primary ? const Color(0xFFFFFFFF) : p.text)),
        ),
      ),
    );
  }
}
