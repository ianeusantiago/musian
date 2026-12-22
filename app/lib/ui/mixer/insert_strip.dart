import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/recording.dart';
import '../controls/desktop_menu.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';
import 'meter.dart';

const double kStripWidth = 56;

/// Armed-for-recording red.
const kArmRed = Color(0xFFE5322D);

/// Desktop-style vertical fader: thin track, flat cap. Vertical drag:
/// 200 px = full range (Shift = fine ×0.1). [onCommit] gets the value at
/// press and at release (one undo step per drag).
class Fader extends StatefulWidget {
  const Fader({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onCommit,
    this.width = 16,
  });

  final double value, min, max, width;
  final ValueChanged<double> onChanged;
  final void Function(double from, double to) onCommit;

  @override
  State<Fader> createState() => _FaderState();
}

class _FaderState extends State<Fader> {
  static const double _dragPixels = 200;
  double? _from;
  double _live = 0;

  void _set(double v) {
    final x = v.clamp(widget.min, widget.max);
    if (x == _live) return;
    _live = x;
    widget.onChanged(x);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final range = widget.max - widget.min;
    final norm = range == 0 ? 0.0 : ((widget.value - widget.min) / range).clamp(0.0, 1.0);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (e.buttons != kPrimaryButton) return;
          _from = widget.value;
          _live = widget.value;
        },
        onPointerMove: (e) {
          if (_from == null) return;
          final fine = HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1.0;
          _set(_live - e.delta.dy / _dragPixels * range * fine);
        },
        onPointerUp: (_) {
          final from = _from;
          _from = null;
          if (from != null && from != _live) widget.onCommit(from, _live);
        },
        onPointerCancel: (_) => _from = null,
        child: SizedBox(
          width: widget.width,
          child: CustomPaint(painter: _FaderPainter(norm, p)),
        ),
      ),
    );
  }
}

class _FaderPainter extends CustomPainter {
  _FaderPainter(this.norm, this.p);
  final double norm;
  final MusianPalette p;

  static const double _cap = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final travel = size.height - _cap;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(cx - 1.5, _cap / 2, 3, travel), const Radius.circular(1.5)),
      Paint()..color = p.faderTrack,
    );
    final y = _cap / 2 + travel * (1 - norm);
    final cap = Rect.fromCenter(center: Offset(cx, y), width: size.width, height: _cap);
    canvas.drawRRect(RRect.fromRectAndRadius(cap, const Radius.circular(2)),
        Paint()..color = p.faderCap);
    canvas.drawRRect(
      RRect.fromRectAndRadius(cap, const Radius.circular(2)),
      Paint()
        ..color = p.textMuted
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawLine(Offset(cap.left + 2, y), Offset(cap.right - 2, y),
        Paint()..color = p.accent);
  }

  @override
  bool shouldRepaint(_FaderPainter old) => old.norm != norm || old.p != p;
}

/// One mixer strip (FL "Wide" layout): name, mute LED, pan, stereo
/// separation, phase/swap, meter + fader. The whole strip selects on press.
class InsertStrip extends ConsumerStatefulWidget {
  const InsertStrip({
    super.key,
    required this.insert,
    required this.selected,
    required this.editing,
    required this.onSelect,
    required this.onStartRename,
    required this.onRenameDone,
    this.source,
  });

  /// The selected insert when it can send here (1..64, not this strip):
  /// the strip shows its send control at the bottom.
  final InsertModel? source;

  final InsertModel insert;
  final bool selected;
  final bool editing;
  final VoidCallback onSelect;
  final VoidCallback onStartRename;

  /// Null = cancelled.
  final ValueChanged<String?> onRenameDone;

  @override
  ConsumerState<InsertStrip> createState() => _InsertStripState();
}

class _InsertStripState extends ConsumerState<InsertStrip> {
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  double? _knobFrom;
  double? _sendFrom;
  bool _finished = false;
  final _sendMenu = MenuController();
  final _inputMenu = MenuController();

  Mixer get _mixer => ref.read(mixerProvider.notifier);
  int get _i => widget.insert.index;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (widget.editing && !_focus.hasFocus) _finish(true);
    });
    if (widget.editing) _beginEdit();
  }

  @override
  void didUpdateWidget(InsertStrip old) {
    super.didUpdateWidget(old);
    if (widget.editing && !old.editing) _beginEdit();
  }

  @override
  void dispose() {
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _beginEdit() {
    _finished = false;
    _ctl.text = widget.insert.name;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _finish(bool commit) {
    if (_finished) return;
    _finished = true;
    final name = _ctl.text.trim();
    widget.onRenameDone(commit && name.isNotEmpty ? name : null);
  }

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  Widget _hinted(String hint, Widget child) => MouseRegion(
        onEnter: (_) => _hint(hint),
        onExit: (_) => _unhint(),
        child: child,
      );

  Widget _knob(Key key, double value, double min, double max, double size,
          ValueChanged<double> live, double Function(InsertModel) cur,
          bool Function(double from, double to) commit,
          {AutoTarget? auto, String? autoName}) =>
      Listener(
        onPointerDown: (_) => _knobFrom = value,
        onPointerUp: (_) {
          final from = _knobFrom;
          _knobFrom = null;
          if (from == null) return;
          final to = cur(ref.read(mixerProvider)[_i]);
          if (to != from) commit(from, to);
        },
        child: auto == null
            ? Knob(key: key, value: value, min: min, max: max, defaultValue: 0, size: size, onChanged: live)
            : AutomationMenu(
                target: auto,
                name: autoName!,
                norm: (value - min) / (max - min),
                builder: (context, automated, l) => Knob(
                  key: key,
                  value: l == null ? value : min + l * (max - min),
                  min: min,
                  max: max,
                  defaultValue: 0,
                  size: size,
                  automated: automated,
                  onChanged: live,
                ),
              ),
      );

  Widget _toggle(Key key, bool on, Widget child, VoidCallback onTap, MusianPalette p) =>
      GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 18,
          height: 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? p.accent : p.contentAlt,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: p.gridLine),
          ),
          child: IconTheme(
            data: IconThemeData(size: 10, color: on ? Colors.white : p.textMuted),
            child: DefaultTextStyle(
              style: TextStyle(fontSize: 9, color: on ? Colors.white : p.textMuted),
              child: child,
            ),
          ),
        ),
      );

  static const double kSendAreaHeight = 42;

  Widget _arrow(Key key, bool on, String hint, VoidCallback onTap, MusianPalette p) => _hinted(
        hint,
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              width: 22,
              height: 14,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? p.accent : p.contentAlt,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: p.gridLine),
              ),
              child: Icon(Icons.arrow_upward, size: 10, color: on ? Colors.white : p.textMuted),
            ),
          ),
        ),
      );

  /// FL-style routing control for the selected insert ([widget.source]).
  Widget _sendArea(MusianPalette p) {
    final src = widget.source;
    if (src == null) return const SizedBox(height: kSendAreaHeight);
    final s = src.index;
    if (_i == 0) {
      return SizedBox(
        height: kSendAreaHeight,
        child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
          _arrow(const Key('mixToMaster'), src.toMaster,
              'Clique: ligar/desligar a saída de ${src.name} para o Master',
              () => _mixer.toggleToMaster(s), p),
        ]),
      );
    }
    final link = src.sends[_i];
    final Widget top;
    if (link == null) {
      top = const SizedBox(height: 18);
    } else if (link.sidechain) {
      top = Container(
        key: Key('mixSendSc$_i'),
        height: 14,
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          border: Border.all(color: p.accent),
          borderRadius: BorderRadius.circular(2),
        ),
        child: Text('SC', style: TextStyle(fontSize: 9, color: p.accent, fontWeight: FontWeight.w600)),
      );
    } else {
      top = _hinted(
        'Arraste: nível do envio (${(link.level * 100).round()} %)',
        Listener(
          onPointerDown: (_) => _sendFrom = link.level,
          onPointerUp: (_) {
            final from = _sendFrom;
            _sendFrom = null;
            if (from != null) _mixer.commitSendLevel(s, _i, from);
          },
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Knob(
              key: Key('mixSendKnob$_i'),
              value: link.level,
              min: 0,
              max: kSendMaxLevel,
              defaultValue: 1,
              color: KnobColor.purple,
              size: 16,
              onChanged: (v) => _mixer.applySendLevel(s, _i, v),
            ),
          ),
        ),
      );
    }
    final sc = link?.sidechain ?? false;
    return SizedBox(
      height: kSendAreaHeight,
      child: MenuAnchor(
        controller: _sendMenu,
        menuChildren: [
          MenuItemButton(
            onPressed: () => _mixer.toggleSidechain(s, _i),
            child: Text(sc ? 'Remover sidechain' : 'Sidechain para esta faixa'),
          ),
        ],
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: (d) => _sendMenu.open(position: d.localPosition),
          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
            top,
            _arrow(
              Key('mixSendArrow$_i'),
              link != null,
              link == null
                  ? 'Clique: enviar ${src.name} para cá  |  Botão direito: sidechain'
                  : 'Clique: remover o envio de ${src.name}  |  Botão direito: menu',
              () => _mixer.toggleSend(s, _i),
              p,
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = widget.insert;
    final i = _i;
    final ledColor = m.solo ? p.solo : (m.mute ? p.ledOff : p.ledOn);
    final lit = m.solo || !m.mute;
    final style = TextStyle(fontSize: 10, color: p.text);
    final meters = ref.watch(mixerMetersProvider);

    final name = widget.editing
        ? CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false),
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: p.content,
                border: Border.all(color: p.accent),
                borderRadius: BorderRadius.circular(2),
              ),
              child: EditableText(
                key: const Key('mixNameField'),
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
          )
        : _hinted(
            'Duplo clique ou F2: renomear',
            GestureDetector(
              key: Key('mixName$i'),
              behavior: HitTestBehavior.opaque,
              onDoubleTap: widget.onStartRename,
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: widget.selected ? p.gridLine : p.contentAlt,
                  borderRadius: BorderRadius.circular(2),
                ),
                child: Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
              ),
            ),
          );

    return SizedBox(
      width: kStripWidth + 2,
      child: Column(children: [
        Expanded(child: _strip(context, p, m, i, ledColor, lit, meters, name)),
        _sendArea(p),
      ]),
    );
  }

  Widget _strip(BuildContext context, MusianPalette p, InsertModel m, int i, Color ledColor,
      bool lit, MixerMeters meters, Widget name) {
    return Listener(
      key: Key('mixStrip$i'),
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => widget.onSelect(),
      child: Container(
        width: kStripWidth,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        padding: const EdgeInsets.fromLTRB(3, 3, 3, 4),
        decoration: BoxDecoration(
          color: i == 0 ? p.panel : p.content,
          border: Border.all(color: widget.selected ? p.accent : p.gridLine,
              width: widget.selected ? 1.5 : 1),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Column(
          children: [
            SizedBox(height: 18, child: name),
            const SizedBox(height: 4),
            _hinted(
              'Clique: mudo  |  Ctrl+clique ou botão direito: solo',
              Listener(
                key: Key('mixLed$i'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  final solo = e.buttons == kSecondaryButton ||
                      HardwareKeyboard.instance.isControlPressed;
                  solo ? _mixer.toggleSolo(i) : _mixer.toggleMute(i);
                },
                child: SizedBox(
                  width: 20,
                  height: 14,
                  child: Center(
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: ledColor,
                        boxShadow: lit
                            ? [BoxShadow(color: ledColor.withValues(alpha: .6), blurRadius: 4)]
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 3),
            _hinted(
              'Panorâmico',
              _knob(Key('mixPan$i'), m.pan, -1, 1, 22, (v) => _mixer.applyPan(i, v),
                  (x) => x.pan, (from, to) => _mixer.setPan(i, to, from: from),
                  auto: AutoTarget(kAutoInsertPan, i), autoName: automationName('Pan', m.name)),
            ),
            const SizedBox(height: 3),
            _hinted(
              'Separação estéreo (esquerda: mono, direita: mais largo)',
              _knob(Key('mixSep$i'), m.stereoSep, -1, 1, 16,
                  (v) => _mixer.applyStereoSep(i, v),
                  (x) => x.stereoSep, (from, to) => _mixer.setStereoSep(i, to, from: from)),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _hinted('Inverter fase',
                    _toggle(Key('mixPhase$i'), m.phase, const Text('Ø'),
                        () => _mixer.togglePhase(i), p)),
                const SizedBox(width: 3),
                _hinted('Trocar canais esquerdo/direito',
                    _toggle(Key('mixSwap$i'), m.swap, const Icon(Icons.swap_horiz),
                        () => _mixer.toggleSwap(i), p)),
              ],
            ),
            if (i != 0) ...[
              const SizedBox(height: 4),
              _inputRow(p),
            ],
            const SizedBox(height: 5),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    key: Key('mixMeter$i'),
                    width: 9,
                    child: ListenableBuilder(
                      listenable: meters,
                      builder: (_, _) {
                        final (l, r) = meters.level(i);
                        return MixerMeter(left: l, right: r);
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  _hinted(
                    'Arraste: volume',
                    AutomationMenu(
                      target: AutoTarget(kAutoInsertVolume, i),
                      name: automationName('Volume', m.name),
                      norm: m.volume / kInsertMaxVolume,
                      builder: (context, automated, l) => Stack(
                        fit: StackFit.passthrough,
                        clipBehavior: Clip.none,
                        children: [
                          Fader(
                            key: Key('mixFader$i'),
                            value: l == null ? m.volume : l * kInsertMaxVolume,
                            min: 0,
                            max: kInsertMaxVolume,
                            onChanged: (v) => _mixer.applyVolume(i, v),
                            onCommit: (from, to) => _mixer.setVolume(i, to, from: from),
                          ),
                          if (automated) const Positioned(left: -3, top: -3, child: AutomatedMark()),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (i != 0) ...[
              const SizedBox(height: 3),
              _output(p, m),
            ],
          ],
        ),
      ),
    );
  }

  /// Audio input selector, arm (red) and "Monitorar" toggle (inserts 1..64).
  Widget _inputRow(MusianPalette p) {
    final i = _i;
    final rec = ref.watch(recordingProvider);
    final r = ref.read(recordingProvider.notifier);
    final label = r.inputLabel(i);
    final has = rec.inputs.containsKey(i);
    final armed = rec.armed.contains(i);
    final monitor = !rec.monitorOff.contains(i);
    return Column(children: [
      _hinted(
        'Entrada: $label',
        MenuAnchor(
          controller: _inputMenu,
          menuChildren: [
            const MenuCaption('Entrada'),
            for (final o in r.inputOptions(i))
              MenuItemButton(
                leadingIcon: MenuMark.radio(
                    o.deviceId == rec.inputs[i]?.deviceId && (o.deviceId == null || o.mode == rec.inputs[i]?.mode)),
                onPressed: () => r.setInput(i, o.deviceId, o.mode),
                child: Text(o.label),
              ),
          ],
          child: GestureDetector(
            key: Key('mixInput$i'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_inputMenu.isOpen) return _inputMenu.close();
              r.refreshDevices();
              _inputMenu.open();
            },
            child: Container(
              height: 14,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: p.contentAlt,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: p.gridLine),
              ),
              child: Text(has ? label : 'Entrada',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 8, color: has ? p.text : p.textMuted)),
            ),
          ),
        ),
      ),
      const SizedBox(height: 3),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        _hinted(
          armed ? 'Desarmar gravação' : 'Armar para gravar',
          GestureDetector(
            key: Key('mixArm$i'),
            behavior: HitTestBehavior.opaque,
            onTap: () => r.toggleArm(i),
            child: Container(
              width: 18,
              height: 14,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: armed ? kArmRed : p.contentAlt,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: p.gridLine),
              ),
              child: Icon(Icons.circle, size: 7, color: armed ? Colors.white : kArmRed),
            ),
          ),
        ),
        const SizedBox(width: 3),
        _hinted('Monitorar a entrada quando armado',
            _toggle(Key('mixMonitor$i'), monitor, const Icon(Icons.headphones), () => r.toggleMonitor(i), p)),
      ]),
    ]);
  }

  /// Output marker: arrow when the insert reaches Master or an audio send,
  /// crossed and dimmed ("Sem saída") otherwise.
  Widget _output(MusianPalette p, InsertModel m) {
    final out = m.toMaster || m.sends.values.any((l) => !l.sidechain);
    final icon = Icon(out ? Icons.arrow_upward : Icons.block,
        size: 10, color: out ? p.textMuted : p.textMuted.withValues(alpha: .5));
    return SizedBox(
      key: Key('mixOut${m.index}'),
      height: 12,
      child: out ? icon : Tooltip(message: 'Sem saída', child: icon),
    );
  }
}
