import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/browser_drag.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/plugin_catalog.dart';
import '../../state/recording.dart';
import '../controls/desktop_menu.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../browser/browser_tree.dart' show loadPreset;
import '../controls/knob.dart';
import 'delay_button.dart';
import 'insert_look_dialog.dart';
import 'insert_menu.dart';
import 'live_control.dart';
import 'mixer_layout.dart';

/// Armed-for-recording red.
const kArmRed = Color(0xFFE5322D);

/// Desktop-style vertical fader: thin track, flat cap. Vertical drag:
/// 200 px = full range (Shift = fine ×0.1). [LiveControl] makes a drag one
/// undo step.
class Fader extends StatefulWidget {
  const Fader({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.width = 16,
  });

  final double value, min, max, width;
  final ValueChanged<double> onChanged;

  @override
  State<Fader> createState() => _FaderState();
}

class _FaderState extends State<Fader> {
  static const double _dragPixels = 200;
  bool _down = false;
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
          _down = true;
          _live = widget.value;
        },
        onPointerMove: (e) {
          if (!_down) return;
          final fine = HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1.0;
          _set(_live - e.localDelta.dy / _dragPixels * range * fine);
        },
        onPointerUp: (_) => _down = false,
        onPointerCancel: (_) => _down = false,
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

/// One mixer strip: name, mute LED, pan, stereo separation, delay, phase and
/// swap, meter + fader, by layout. The whole strip selects on press. Only the
/// strips on screen exist (see mixer.dart).
class InsertStrip extends ConsumerStatefulWidget {
  const InsertStrip({
    super.key,
    required this.index,
    required this.metrics,
    required this.editing,
    required this.onStartRename,
    required this.onRenameDone,
  });

  final int index;
  final StripMetrics metrics;
  final bool editing;
  final VoidCallback onStartRename;

  /// Null = cancelled.
  final ValueChanged<String?> onRenameDone;

  @override
  ConsumerState<InsertStrip> createState() => _InsertStripState();
}

class _InsertStripState extends ConsumerState<InsertStrip> with AutomaticKeepAliveClientMixin {
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  bool _finished = false;
  final _sendMenu = MenuController();
  final _inputMenu = MenuController();
  final _insertMenu = MenuController();

  /// A name being typed is not lost by scrolling away.
  @override
  bool get wantKeepAlive => widget.editing;

  Mixer get _mixer => ref.read(mixerProvider.notifier);
  int get _i => widget.index;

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
    if (widget.editing != old.editing) updateKeepAlive();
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
    _ctl.text = ref.read(mixerProvider)[_i].name;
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

  void _tip(String s) => ref.read(hintProvider.notifier).tip(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  Widget _hinted(String hint, Widget child) => MouseRegion(
        onEnter: (_) => _tip(hint),
        onExit: (_) => _unhint(),
        child: child,
      );

  Widget _knob(Key key, LiveParam<double> param, double value, double size, {AutoTarget? auto, String? autoName}) =>
      LiveControl<double>(
        param: param,
        resetValue: 0,
        builder: (_, change) {
          Widget knob(bool automated, double? live) => Knob(
                key: key,
                value: live == null ? value : live * 2 - 1,
                min: -1,
                max: 1,
                defaultValue: 0,
                size: size,
                automated: automated,
                onChanged: change,
              );
          return auto == null
              ? knob(false, null)
              : AutomationMenu(
                  target: auto,
                  name: autoName!,
                  norm: (value + 1) / 2,
                  builder: (_, automated, live) => knob(automated, live),
                );
        },
      );

  Widget _toggle(Key key, bool on, Widget child, VoidCallback onTap, MusianPalette p) =>
      GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: _small.width,
          height: _small.height,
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

  /// Of the delay, phase and swap buttons.
  static const _small = Size(14, 14);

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

  /// Right-click menu of the link from [s] to this strip.
  List<Widget> _sendItems(int s, SendLink? link) => [
        if (link == null) ...[
          MenuItemButton(onPressed: () => _mixer.toggleSend(s, _i), child: const Text('Enviar para esta faixa')),
          MenuItemButton(
              onPressed: () => _mixer.toggleSidechain(s, _i), child: const Text('Sidechain para esta faixa')),
        ] else ...[
          MenuItemButton(
            key: const Key('sendPre'),
            leadingIcon: MenuMark.check(link.pre),
            onPressed: () => _mixer.toggleSendPre(s, _i),
            child: const Text('Pré-fader'),
          ),
          MenuItemButton(
            key: const Key('sendSc'),
            leadingIcon: MenuMark.check(link.sidechain),
            onPressed: () => _mixer.toggleSendKind(s, _i),
            child: const Text('Sidechain'),
          ),
          if (!link.sidechain)
            MenuItemButton(
              key: const Key('sendAutomate'),
              onPressed: () => ref.read(automationsProvider.notifier).createClip(AutoTarget(kAutoSendLevel, s, _i),
                  _sendAutoName(s), link.level / kSendMaxLevel),
              child: const Text('Criar automação'),
            ),
          if (!link.sidechain) ...controllerItems(ref, AutoTarget(kAutoSendLevel, s, _i), _sendAutoName(s)),
          MenuItemButton(
              key: const Key('sendRemove'), onPressed: () => _mixer.removeSend(s, _i), child: const Text('Remover')),
        ],
      ];

  String _sendAutoName(int s) =>
      insertAutoName(AutoTarget(kAutoSendLevel, s, _i), (i) => ref.read(mixerProvider)[i].name)!;

  /// FL-style routing control for the selected insert, when it can send here.
  Widget _sendArea(MusianPalette p) {
    final s = ref.watch(selectedInsertProvider);
    if (s == 0 || s == _i) return const SizedBox(height: kSendAreaHeight);
    final (srcName, toMaster, link) =
        ref.watch(mixerProvider.select((l) => (l[s].name, l[s].toMaster, l[s].sends[_i])));
    if (_i == 0) {
      return SizedBox(
        height: kSendAreaHeight,
        child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
          _arrow(const Key('mixToMaster'), toMaster, 'Clique: ligar/desligar a saída de $srcName para o Master',
              () => _mixer.toggleToMaster(s), p),
        ]),
      );
    }
    // Pre-fader: a small "P" beside the knob or badge.
    Widget tapped(Widget child) => link?.pre ?? false
        ? Stack(clipBehavior: Clip.none, children: [
            child,
            Positioned(
              left: -9,
              top: 1,
              child: Text('P', key: Key('mixSendPre$_i'),
                  style: TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: p.accent)),
            ),
          ])
        : child;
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
        'Arraste: nível do envio (${(link.level * 100).round()} %)${link.pre ? ', pré-fader' : ''}'
        '  |  Botão direito: menu',
        LiveControl<double>(
          param: _mixer.sendParam(s, _i),
          resetValue: 1,
          builder: (_, change) => Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: AutomationMenu(
              target: AutoTarget(kAutoSendLevel, s, _i),
              name: _sendAutoName(s),
              norm: link.level / kSendMaxLevel,
              items: _sendItems(s, link),
              builder: (_, automated, live) => Knob(
                key: Key('mixSendKnob$_i'),
                value: live == null ? link.level : live * kSendMaxLevel,
                min: 0,
                max: kSendMaxLevel,
                defaultValue: 1,
                color: KnobColor.purple,
                size: 16,
                automated: automated,
                onChanged: change,
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: kSendAreaHeight,
      child: MenuAnchor(
        controller: _sendMenu,
        menuChildren: _sendItems(s, link),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: (d) => _sendMenu.open(position: d.localPosition),
          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
            tapped(top),
            _arrow(
              Key('mixSendArrow$_i'),
              link != null,
              link == null
                  ? 'Clique: enviar $srcName para cá  |  Botão direito: sidechain'
                  : 'Clique: remover o envio de $srcName  |  Botão direito: menu',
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
    super.build(context); // keep-alive
    final p = Theme.of(context).extension<MusianPalette>()!;
    final i = _i;
    final m = ref.watch(mixerProvider.select((l) => l[i]));
    final selected = ref.watch(selectedInsertProvider.select((s) => s == i));
    // Off while something else is soloed, unless its routing (or lock) keeps it.
    final heard = ref.watch(soloHeardProvider.select((s) => s == null || s.contains(i)));
    final lit = !m.mute && heard;
    final ledColor = m.solo ? p.solo : (lit ? p.ledOn : p.ledOff);
    final style = TextStyle(fontSize: 10, color: p.text);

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
            '${m.name}  |  Duplo clique: renomear  |  F2 ou botão do meio: cor e ícone  |  Botão direito: menu',
            GestureDetector(
              key: Key('mixName$i'),
              behavior: HitTestBehavior.opaque,
              onDoubleTap: widget.onStartRename,
              child: InsertName(look: m.look, selected: selected),
            ),
          );

    return SizedBox(
      width: widget.metrics.extent,
      child: Column(children: [
        Expanded(child: _drop(p, _strip(context, p, m, i, ledColor, lit || m.solo, selected, name))),
        _sendArea(p),
      ]),
    );
  }

  /// From the Browser: a track preset becomes this insert's sound; an effect
  /// or its preset goes to the first free slot.
  Widget _drop(MusianPalette p, Widget strip) => DragTarget<BrowserDrag>(
        key: Key('mixDrop$_i'),
        onWillAcceptWithDetails: (d) => switch (d.data) {
          PluginDrag(:final plugin) => plugin.isEffect,
          final PresetDrag x => x.kind == PresetKind.mixer || x.kind == PresetKind.effect,
          SampleDrag() => false,
        },
        onAcceptWithDetails: (d) {
          ref.read(selectedInsertProvider.notifier).select(_i);
          if (d.data case PluginDrag(:final plugin)) {
            ref.read(pluginActionsProvider).add(plugin);
          } else if (d.data case PresetDrag(:final path)) {
            loadPreset(ref, path, insert: _i);
          }
        },
        builder: (context, over, _) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(color: over.isEmpty ? null : p.accent.withValues(alpha: .25)),
          child: strip,
        ),
      );

  Widget _strip(BuildContext context, MusianPalette p, InsertModel m, int i, Color ledColor,
      bool lit, bool selected, Widget name) {
    final d = widget.metrics;
    return MenuAnchor(
      controller: _insertMenu,
      menuChildren: insertMenuItems(context, ref, m),
      child: GestureDetector(
      onSecondaryTapUp: (e) => _insertMenu.open(position: e.localPosition),
      child: Listener(
      key: Key('mixStrip$i'),
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        ref.read(selectedInsertProvider.notifier).select(i);
        if (e.buttons == kMiddleMouseButton) showInsertLookDialog(context, ref, i);
      },
      child: Container(
        width: d.width,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        padding: const EdgeInsets.fromLTRB(3, 3, 3, 4),
        decoration: BoxDecoration(
          color: i == 0 ? p.panel : p.content,
          border: Border.all(color: selected ? p.accent : p.gridLine, width: selected ? 1.5 : 1),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Column(
          children: [
            SizedBox(height: 18, child: name),
            const SizedBox(height: 4),
            _hinted(
              'Clique: mudo  |  Botão direito: solo  |  Alt+clique: solo com roteamento  |  Shift+clique: travar',
              // The strip's menu does not open over the LED.
              GestureDetector(
                onSecondaryTap: () {},
                child: Listener(
                key: Key('mixLed$i'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  if (e.buttons == kMiddleMouseButton) return;
                  final kb = HardwareKeyboard.instance;
                  if (kb.isAltPressed) {
                    _mixer.toggleSoloRouting(i);
                  } else if (e.buttons == kSecondaryButton || kb.isControlPressed) {
                    _mixer.toggleSolo(i);
                  } else if (kb.isShiftPressed) {
                    _mixer.toggleLock(i);
                  } else {
                    _mixer.toggleMute(i);
                  }
                },
                child: SizedBox(
                  width: 26,
                  height: 14,
                  child: Stack(alignment: Alignment.center, children: [
                    if (m.locked)
                      Positioned(
                          right: 0,
                          child: Icon(Icons.lock, key: Key('mixLock$i'), size: 8, color: p.textMuted)),
                    Container(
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
                  ]),
                ),
              ),
              ),
            ),
            const SizedBox(height: 3),
            _hinted(
              'Panorâmico',
              _knob(Key('mixPan$i'), _mixer.panParam(i), m.pan, d.pan,
                  auto: AutoTarget(kAutoInsertPan, i), autoName: automationName('Pan', m.name)),
            ),
            if (d.details) ...[
              const SizedBox(height: 3),
              _hinted('Separação estéreo (esquerda: mono, direita: mais largo)',
                  _knob(Key('mixSep$i'), _mixer.sepParam(i), m.stereoSep, 16)),
              const SizedBox(height: 4),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                DelayButton(insert: i, size: _small),
                const SizedBox(width: 1),
                _hinted('Inverter fase',
                    _toggle(Key('mixPhase$i'), m.phase, const Icon(Icons.swap_vert), () => _mixer.togglePhase(i), p)),
                const SizedBox(width: 1),
                _hinted('Trocar canais esquerdo/direito',
                    _toggle(Key('mixSwap$i'), m.swap, const Icon(Icons.swap_horiz), () => _mixer.toggleSwap(i), p)),
              ]),
              if (i != 0) ...[
                const SizedBox(height: 4),
                _inputRow(p),
              ],
            ],
            const SizedBox(height: 5),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    key: Key('mixMeter$i'),
                    width: d.meter,
                    child: StripMeter(i),
                  ),
                  SizedBox(width: d.gap),
                  _hinted(
                    'Volume: ${volumeDb(m.volume)}',
                    LiveControl<double>(
                      param: _mixer.volumeParam(i),
                      builder: (_, change) => AutomationMenu(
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
                            width: d.fader,
                            onChanged: change,
                          ),
                          if (automated) const Positioned(left: -3, top: -3, child: AutomatedMark()),
                        ],
                      ),
                    ),
                    ),
                  ),
                ],
              ),
            ),
            if (d.decibels) ...[
              const SizedBox(height: 3),
              Text(volumeDb(m.volume), key: Key('mixDb$i'), style: musianMono.copyWith(fontSize: 9, color: p.textMuted)),
            ],
            if (i != 0) ...[
              const SizedBox(height: 3),
              _output(p, m),
            ],
          ],
        ),
      ),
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
