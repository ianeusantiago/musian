import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/instruments.dart';
import '../../state/notes.dart';
import '../../state/sampler_settings.dart';
import '../../theme/musian_theme.dart';
import '../../state/automation.dart';
import '../../state/audio_editor.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';
import '../instruments/instrument_window.dart';
import '../windows/window_manager.dart';
import 'graph_editor.dart';
import 'rack_menus.dart';
import 'step_button.dart';
import '../../state/channel_groups.dart';

const double kChannelRowHeight = 26;
const double _nameWidth = 92;

/// Row-local x of the step strip: LED 4+16, pan 4+18, vol 4+18, pitch 4+18,
/// slot 6+24, name 4+92, gap 6 (keep in sync with [ChannelRow.build]).
const double kStepStripLeft = 4 + 16 + 4 + 18 + 4 + 18 + 4 + 18 + 6 + 24 + 4 + _nameWidth + 6;

/// Vertical drag per insert step on the mixer slot (FL-style).
const double kInsertNotchPx = 8;

/// One Channel Rack row (FL §3.2 order): LED, pan, volume, mixer slot,
/// channel button, step pads, selection light.
class ChannelRow extends ConsumerStatefulWidget {
  const ChannelRow({
    super.key,
    required this.index,
    required this.channel,
    required this.selected,
    required this.onSelect,
    this.picked = false,
    this.audible = true,
  });

  /// In the rack selection (selection light; rack menu targets).
  final bool picked;

  /// Audible under the mute/solo/lock rules (LED lit).
  final bool audible;
  final int index;
  final ChannelModel channel;
  final bool selected;
  final VoidCallback onSelect;

  @override
  ConsumerState<ChannelRow> createState() => _ChannelRowState();
}

class _ChannelRowState extends ConsumerState<ChannelRow> {
  final _menu = MenuController();
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  final _fieldKey = GlobalKey();
  bool _editing = false;
  bool _routed = false;

  // Paint-drag over the step strip.
  List<bool>? _before;
  List<bool>? _live;
  bool _paint = true;
  int? _lastStep;

  // Knob drags are recorded as one undo step each.
  double? _knobFrom;

  // Mixer slot drag.
  int? _insertFrom;
  double _insertDy = 0;

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  int get _id => widget.channel.id;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (_editing && !_focus.hasFocus) _finish(true);
    });
  }

  @override
  void dispose() {
    _unroute();
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  // ---- rename (inline EditableText, like the playlist track header) ----

  void _startEdit() {
    _ctl.text = widget.channel.name;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    _routed = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _onPointer(PointerEvent e) {
    if (e is! PointerDownEvent) return;
    final box = _fieldKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    if (!(Offset.zero & box.size).contains(box.globalToLocal(e.position))) _finish(true);
  }

  void _unroute() {
    if (!_routed) return;
    _routed = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
  }

  void _finish(bool commit) {
    if (!_editing) return;
    _unroute();
    final name = _ctl.text.trim();
    setState(() => _editing = false);
    if (commit && name.isNotEmpty) _rack.rename(_id, name);
  }

  // ---- steps ----

  void _stepDown(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton && e.buttons != kSecondaryButton) return;
    final i = stepAt(e.localPosition.dx, widget.channel.steps.length);
    if (i == null) return;
    _before = List.of(widget.channel.steps);
    _live = List.of(widget.channel.steps);
    _paint = e.buttons == kSecondaryButton ? false : !_live![i];
    _lastStep = null;
    _paintAt(i);
  }

  void _paintAt(int i) {
    final live = _live;
    if (live == null || i == _lastStep) return;
    _lastStep = i;
    if (live[i] == _paint) return;
    live[i] = _paint;
    _rack.applySteps(_id, live);
  }

  void _stepMove(PointerMoveEvent e) {
    final i = stepAt(e.localPosition.dx, widget.channel.steps.length);
    if (i != null) _paintAt(i);
  }

  void _stepUp(PointerEvent _) {
    final before = _before, live = _live;
    _before = _live = null;
    if (before == null || live == null) return;
    if (!listEquals(before, live)) _rack.commitSteps(_id, before, live);
  }

  // ---- LED / channel button ----

  void _ledDown(PointerDownEvent e) {
    final kb = HardwareKeyboard.instance;
    if (kb.isShiftPressed) {
      _rack.toggleLock(_id);
    } else if (kb.isAltPressed) {
      _rack.muteGroup();
    } else if (e.buttons == kSecondaryButton || kb.isControlPressed) {
      _rack.toggleSolo(_id);
    } else {
      _rack.toggleMute(_id);
    }
  }

  void _nameTap() {
    if (HardwareKeyboard.instance.isControlPressed) {
      _rack.preview(_id);
    } else {
      widget.onSelect();
      if (widget.channel.isSampler) ref.read(windowManagerProvider.notifier).openChannelSettings(_id);
    }
  }

  /// Channel PITCH (sampler setting 9, ±200 cents), kind-2 automatable.
  Widget _pitchKnob(int i) {
    final v = widget.channel.samplerParams[SmP.pitchCents];
    return MouseRegion(
      onEnter: (_) => _hint('Pitch do canal (±2 semitons)  |  Duplo clique: 0  |  Botão direito: automação'),
      onExit: (_) => _unhint(),
      child: Listener(
        onPointerDown: (_) => _knobFrom = v,
        onPointerUp: (_) {
          final from = _knobFrom;
          _knobFrom = null;
          if (from != null) _rack.commitSamplerParam(_id, SmP.pitchCents, from);
        },
        child: AutomationMenu(
          target: AutoTarget(kAutoChannelPitch, _id),
          name: automationName('Pitch', widget.channel.name),
          norm: (v + 200) / 400,
          builder: (context, automated, live) => Knob(
            key: Key('chPitch$i'),
            value: live == null ? v : -200 + live * 400,
            min: -200,
            max: 200,
            defaultValue: 0,
            color: KnobColor.purple,
            size: 18,
            automated: automated,
            onChanged: (x) => _rack.applySamplerParam(_id, SmP.pitchCents, x),
          ),
        ),
      ),
    );
  }

  Widget _knob({
    required Key key,
    required double value,
    required double min,
    required double max,
    required double def,
    required bool volume,
  }) =>
      Listener(
        onPointerDown: (_) => _knobFrom = value,
        onPointerUp: (_) {
          final from = _knobFrom;
          _knobFrom = null;
          final now = _rack.byId(_id);
          if (from == null || now == null) return;
          final cur = volume ? now.volume : now.pan;
          if (cur == from) return;
          volume ? _rack.setVolume(_id, cur, from: from) : _rack.setPan(_id, cur, from: from);
        },
        child: AutomationMenu(
          target: AutoTarget(volume ? kAutoChannelVolume : kAutoChannelPan, _id),
          name: automationName(volume ? 'Volume' : 'Pan', widget.channel.name),
          norm: (value - min) / (max - min),
          builder: (context, automated, live) => Knob(
            key: key,
            value: live == null ? value : min + live * (max - min),
            min: min,
            max: max,
            defaultValue: def,
            size: 18,
            automated: automated,
            onChanged: (v) => volume ? _rack.applyVolume(_id, v) : _rack.applyPan(_id, v),
          ),
        ),
      );

  void _slotDown(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton) return;
    _insertFrom = widget.channel.insert;
    _insertDy = 0;
  }

  void _slotMove(PointerMoveEvent e) {
    final from = _insertFrom;
    if (from == null) return;
    _insertDy -= e.delta.dy;
    final to = (from + (_insertDy / kInsertNotchPx).round()).clamp(0, 32);
    if (to != _rack.byId(_id)?.insert) _rack.applyInsert(_id, to);
  }

  void _slotUp(PointerEvent _) {
    final from = _insertFrom;
    _insertFrom = null;
    final now = _rack.byId(_id)?.insert;
    if (from == null || now == null || now == from) return;
    _rack.setInsert(_id, now, from: from);
  }

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  void _openSynth() {
    widget.onSelect();
    ref.read(windowManagerProvider.notifier).openSynth(_id);
  }

  void _openInstrument() {
    widget.onSelect();
    openInstrumentWindow(ref, _id);
  }

  void _openPianoRoll() {
    widget.onSelect();
    ref.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final c = widget.channel;
    final i = widget.index;
    final lit = widget.audible;
    final ledColor = c.solo ? p.solo : (lit ? p.ledOn : p.ledOff);
    final style = TextStyle(fontSize: 11, color: p.text);
    return SizedBox(
      height: kChannelRowHeight,
      child: Row(
        children: [
          const SizedBox(width: 4),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint(
                'Clique: mudo  |  Ctrl+clique ou botão direito: solo  |  Shift+clique: travar  |  Alt+clique: mudo do grupo'),
            onExit: (_) => _unhint(),
            child: Listener(
              key: Key('chLed$i'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: _ledDown,
              child: SizedBox(
                width: 16,
                height: kChannelRowHeight,
                child: Center(
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ledColor,
                      border: c.locked ? Border.all(color: p.accent, width: 1.5) : null,
                      boxShadow: lit
                          ? [BoxShadow(color: ledColor.withValues(alpha: .6), blurRadius: 4)]
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _knob(
            key: Key('chPan$i'),
            value: c.pan,
            min: -1,
            max: 1,
            def: 0,
            volume: false,
          ),
          const SizedBox(width: 4),
          _knob(
            key: Key('chVol$i'),
            value: c.volume,
            min: 0,
            max: kChannelMaxVolume,
            def: kChannelDefaultVolume,
            volume: true,
          ),
          const SizedBox(width: 4),
          if (c.takesSamplerParam(SmP.pitchCents)) _pitchKnob(i) else const SizedBox(width: 18),
          const SizedBox(width: 6),
          MouseRegion(
            cursor: SystemMouseCursors.resizeUpDown,
            onEnter: (_) => _hint('Arraste para escolher a faixa do Mixer'),
            onExit: (_) => _unhint(),
            child: Listener(
              key: Key('chInsert$i'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: _slotDown,
              onPointerMove: _slotMove,
              onPointerUp: _slotUp,
              onPointerCancel: _slotUp,
              child: SizedBox(
                width: 24,
                height: kChannelRowHeight,
                child: Center(
                  child: Text(c.insert == 0 ? '---' : '${c.insert}',
                      textAlign: TextAlign.center,
                      style: musianMono.copyWith(
                          fontSize: 10, color: c.insert == 0 ? p.textMuted : p.text)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          MenuAnchor(
            controller: _menu,
            menuChildren: [
              if (c.isSynth)
                MenuItemButton(onPressed: _openSynth, child: const Text('Abrir Musian Synth')),
              if (c.instrument case final s?) ...[
                MenuItemButton(onPressed: _openInstrument, child: Text('Abrir ${s.name}')),
                MenuItemButton(
                    onPressed: () => ref.read(windowManagerProvider.notifier).openChannelSettings(_id),
                    child: const Text('Configurações do canal')),
              ],
              if (!c.isLayer)
                SubmenuButton(
                    menuChildren: replaceInstrumentItems(ref, c), child: const Text('Trocar instrumento')),
              if (!c.isSynth && !c.isInstrument)
                MenuItemButton(
                  key: const Key('editAudio'),
                  onPressed: () => ref.read(audioEditorProvider.notifier).openChannel(_id),
                  child: const Text('Editar áudio…'),
                ),
              MenuItemButton(onPressed: _openPianoRoll, child: const Text('Piano Roll')),
              MenuItemButton(
                  onPressed: () {
                    widget.onSelect();
                    ref.read(graphEditorProvider.notifier).open();
                  },
                  child: const Text('Graph Editor')),
              MenuItemButton(onPressed: _startEdit, child: const Text('Renomear')),
              SubmenuButton(menuChildren: [
                for (var k = 0; k < p.trackStrip.length; k++)
                  MenuItemButton(
                    key: Key('chColor$k'),
                    onPressed: () => _rack.setColor(_id, k),
                    child: Container(width: 40, height: 10, color: p.trackStrip[k]),
                  ),
              ], child: const Text('Cor')),
              if (c.isSampler) ...[
                MenuItemButton(
                    onPressed: () => guardLoad(ref, () async => await _rack.loadSample(_id)),
                    child: const Text('Carregar sample…')),
                MenuItemButton(onPressed: () => _rack.toggleCutSelf(_id), child: const Text('Cortar a si mesmo')),
              ],
              if (c.isLayer)
                MenuItemButton(
                    onPressed: () => _rack.setLayerChildren(_id, [
                          for (final x in _rack.targets())
                            if (x.id != _id) x.id,
                        ]),
                    child: const Text('Filhos: canais selecionados')),
              MenuItemButton(onPressed: () => _rack.clone(_id), child: const Text('Clonar')),
              MenuItemButton(onPressed: () => _rack.remove(_id), child: const Text('Apagar canal')),
              for (final n in const [2, 4, 8])
                MenuItemButton(
                  onPressed: () => _rack.fillEvery(_id, n),
                  child: Text('Preencher a cada $n passos'),
                ),
              MenuItemButton(onPressed: () => _rack.rotate(_id, -1), child: const Text('Girar para a esquerda')),
              MenuItemButton(onPressed: () => _rack.rotate(_id, 1), child: const Text('Girar para a direita')),
              MenuItemButton(
                  onPressed: () => guardLoad(ref, () async => await _rack.insertAfter(_id, synth: false)),
                  child: const Text('Inserir sample…')),
              MenuItemButton(
                  onPressed: () => guardLoad(ref, () async => await _rack.insertAfter(_id, synth: true)),
                  child: const Text('Inserir Musian Synth')),
              for (final s in kInstruments)
                MenuItemButton(
                    onPressed: () => _rack.insertInstrumentAfter(_id, s), child: Text('Inserir ${s.name}')),
            ],
            child: SizedBox(
              width: _nameWidth,
              height: kChannelRowHeight - 6,
              child: _editing
                  ? CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false),
                      },
                      child: KeyedSubtree(
                        key: _fieldKey,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: p.content,
                            border: Border.all(color: p.accent),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: EditableText(
                            key: Key('chNameField$i'),
                            controller: _ctl,
                            focusNode: _focus,
                            style: style,
                            cursorColor: p.accent,
                            backgroundCursorColor: Colors.transparent,
                            selectionColor: p.accent.withValues(alpha: .35),
                            maxLines: 1,
                            onSubmitted: (_) => _finish(true),
                          ),
                        ),
                      ),
                    )
                  : MouseRegion(
                      cursor: SystemMouseCursors.click,
                      onEnter: (_) => _hint(c.isInstrument
                          ? c.instrument == null
                              ? kUnknownInstrumentHint
                              : 'Clique: selecionar  |  Duplo clique: abrir ${c.instrument!.name}  |  Ctrl+clique: ouvir  |  Botão direito: menu'
                          : c.isSynth
                          ? 'Clique: selecionar  |  Duplo clique: abrir Musian Synth  |  Ctrl+clique: ouvir  |  Botão direito: menu'
                          : 'Clique: configurações do canal  |  Ctrl+clique: ouvir  |  Botão direito: menu'),
                      onExit: (_) => _unhint(),
                      child: GestureDetector(
                        key: Key('chName$i'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _nameTap,
                        onDoubleTap: c.isSynth ? _openSynth : (c.instrument != null ? _openInstrument : null),
                        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: widget.selected ? p.gridLine : p.contentAlt,
                            border: Border.all(color: p.gridLine),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Row(children: [
                            if (c.isLayer) ...[
                              Text('⧉',
                                  key: Key('chLayerIcon$i'),
                                  style: TextStyle(fontSize: 11, height: 1, color: p.accent)),
                              const SizedBox(width: 3),
                            ],
                            if (c.colorIndex != 0) ...[
                              Container(width: 3, height: 12, color: p.trackStrip[c.colorIndex % p.trackStrip.length]),
                              const SizedBox(width: 3),
                            ],
                            if (c.isInstrument) ...[
                              Text(c.instrument == null ? '?' : '◆',
                                  key: Key('chInstIcon$i'),
                                  style: TextStyle(fontSize: 9, height: 1, color: c.instrument == null ? p.record : p.accent)),
                              const SizedBox(width: 3),
                            ],
                            if (c.isSynth) ...[
                              Text('∿',
                                  key: Key('chSynthIcon$i'),
                                  style: TextStyle(
                                      fontSize: 12, height: 1, color: const Color(0xFF9650F0))),
                              const SizedBox(width: 3),
                            ],
                            Expanded(
                              child: Text(c.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                            ),
                          ]),
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 6),
          if (c.notes.isNotEmpty)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => _hint('Clique: abrir no Piano Roll'),
              onExit: (_) => _unhint(),
              child: GestureDetector(
                key: Key('notesPreview$i'),
                behavior: HitTestBehavior.opaque,
                onTap: _openPianoRoll,
                child: SizedBox(
                  width: stepStripWidth(c.steps.length),
                  height: kChannelRowHeight,
                  child: CustomPaint(
                      painter: _NotesPreviewPainter(c.notes, c.steps.length * kStepTicks, p)),
                ),
              ),
            )
          else
          Listener(
            key: Key('steps$i'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: _stepDown,
            onPointerMove: _stepMove,
            onPointerUp: _stepUp,
            onPointerCancel: _stepUp,
            child: SizedBox(
              width: stepStripWidth(c.steps.length),
              height: kChannelRowHeight,
              child: Stack(
                children: [
                  for (var s = 0; s < c.steps.length; s++)
                    Positioned(
                      left: stepLeft(s),
                      top: (kChannelRowHeight - kStepHeight) / 2,
                      child: StepButton(key: Key('step${i}_$s'), index: s, on: c.steps[s]),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint('Clique: selecionar para os comandos do Channel Rack'),
            onExit: (_) => _unhint(),
            child: GestureDetector(
              key: Key('chSel$i'),
              behavior: HitTestBehavior.opaque,
              onTap: () => ref.read(rackSelectionProvider.notifier).toggle(_id),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
                child: Container(
                  width: 5,
                  height: kChannelRowHeight - 10,
                  decoration: BoxDecoration(
                    color: widget.picked ? p.accent : (widget.selected ? p.ledOn : p.ledOff),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

/// Mini view of the channel's notes in place of the step pads.
class _NotesPreviewPainter extends CustomPainter {
  _NotesPreviewPainter(this.notes, this.patternTicks, this.p);
  final List<NoteModel> notes;
  final int patternTicks;
  final MusianPalette p;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(0, 3, size.width, size.height - 6);
    canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(3)), Paint()..color = p.contentAlt);
    if (notes.isEmpty || patternTicks <= 0) return;
    var lo = notes.first.pitch, hi = notes.first.pitch;
    for (final n in notes) {
      if (n.pitch < lo) lo = n.pitch;
      if (n.pitch > hi) hi = n.pitch;
    }
    const rowH = 2.0;
    final span = r.height - 4 - rowH;
    for (final n in notes) {
      if (n.start >= patternTicks) continue;
      final x0 = r.left + n.start / patternTicks * r.width;
      final x1 = r.left + n.end.clamp(0, patternTicks) / patternTicks * r.width;
      final y = r.top + 2 + (hi == lo ? span / 2 : (hi - n.pitch) / (hi - lo) * span);
      canvas.drawRect(Rect.fromLTRB(x0, y, x1 < x0 + 1 ? x0 + 1 : x1, y + rowH),
          Paint()..color = p.accent.withValues(alpha: n.muted ? .4 : 1));
    }
  }

  @override
  bool shouldRepaint(_NotesPreviewPainter old) => old.notes != notes || old.p != p;
}
