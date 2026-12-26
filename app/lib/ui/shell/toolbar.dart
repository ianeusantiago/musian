import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/hint.dart';
import '../../state/patterns.dart';
import '../../state/project_state.dart';
import '../../state/recording.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/desktop_menu.dart';
import '../controls/knob.dart';
import 'menu_bar.dart' show BarScroll;
import 'play_tools.dart';

const double kToolbarHeight = 52;
const _grape = Color(0xFF5A2D82);

/// Glass transport bar (mockup v4 `.toolbar`). SWING drives the engine;
/// PITCH is UI state only for now.
class ShellToolbar extends ConsumerStatefulWidget {
  const ShellToolbar({super.key, required this.meter});

  /// Smoothed master peak (left, right), 0..1.
  final ValueListenable<(double, double)> meter;

  @override
  ConsumerState<ShellToolbar> createState() => _ShellToolbarState();
}

class _ShellToolbarState extends ConsumerState<ShellToolbar> {
  double _pitch = 0;

  @override
  Widget build(BuildContext context) {
    final playing = ref.watch(projectProvider.select((s) => s.isPlaying));
    final pos = ref.watch(projectProvider.select((s) => s.positionRealFrames));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final song = ref.watch(projectProvider.select((s) => s.songMode));
    final metronome = ref.watch(projectProvider.select((s) => s.metronome));
    final vol = ref.watch(projectProvider.select((s) => s.masterVolume));
    final project = ref.read(projectProvider.notifier);
    final rec = ref.watch(recordingProvider);
    return SizedBox(
      height: kToolbarHeight,
      child: BarScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    _Pill(
                      key: const Key('patSong'),
                      text: song ? 'SONG ◂ PAT' : 'PAT ▸ SONG',
                      onTap: project.toggleSongMode,
                    ),
                    const SizedBox(width: 10),
                    _RoundButton(
                      key: const Key('play'),
                      fill: playing
                          ? Theme.of(context).extension<MusianPalette>()!.accent
                          : Colors.white,
                      icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      iconColor: playing ? Colors.white : _grape,
                      onTap: project.togglePlay,
                    ),
                    const SizedBox(width: 10),
                    _RoundButton(
                      key: const Key('stop'),
                      icon: Icons.stop_rounded,
                      onTap: project.stopToStart,
                    ),
                    const SizedBox(width: 10),
                    RecordMenu(
                      child: _RoundButton(
                        key: const Key('record'),
                        fill: rec.record ? const Color(0xFFE5322D) : Colors.white.withValues(alpha: .2),
                        icon: Icons.circle,
                        iconSize: 11,
                        iconColor: rec.record ? Colors.white : const Color(0xFFF26A1B),
                        onTap: ref.read(recordingProvider.notifier).toggleRecord,
                      ),
                    ),
                    const SizedBox(width: 6),
                    _Pill(
                      key: const Key('countIn'),
                      text: 'Contagem',
                      active: rec.countIn,
                      onTap: ref.read(recordingProvider.notifier).toggleCountIn,
                    ),
                    const SizedBox(width: 6),
                    const TypingPianoButton(),
                    const SizedBox(width: 10),
                    _Visor(
                      time: _fmtTime(pos, sr),
                      bpm: bpm,
                      onBpm: _setBpm,
                      onAutomate: () => ref.read(automationsProvider.notifier).createTempoClip(),
                    ),
                    const SizedBox(width: 10),
                    _labelled(
                      'VOL',
                      AutomationMenu(
                        target: const AutoTarget(kAutoMasterVolume),
                        name: automationName('Volume', 'Principal'),
                        norm: vol,
                        builder: (context, automated, l) => Knob(
                          value: l ?? vol,
                          defaultValue: .8,
                          color: KnobColor.yellow,
                          automated: automated,
                          onChanged: project.turnMasterVolume,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _labelled(
                      'PITCH',
                      Knob(
                        value: _pitch,
                        min: -1,
                        max: 1,
                        defaultValue: 0,
                        color: KnobColor.purple,
                        onChanged: (v) => setState(() => _pitch = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _labelled(
                      'SWING',
                      Knob(
                        key: const Key('swingKnob'),
                        value: ref.watch(projectProvider.select((s) => s.swing)),
                        defaultValue: 0,
                        color: KnobColor.orange,
                        onChanged: ref.read(projectProvider.notifier).turnSwing,
                      ),
                    ),
                    const SizedBox(width: 10),
                    _Pill(
                      text: '♩ Metrônomo',
                      active: metronome,
                      onTap: project.toggleMetronome,
                    ),
                    const SizedBox(width: 10),
                    const PatternPicker(),
                  ],
                ),
                Row(
                  children: [
                    const SizedBox(width: 10),
                    const _HintDisplay(),
                    const SizedBox(width: 10),
                    _Meter(meter: widget.meter),
                    const SizedBox(width: 10),
                    const _Pill(text: 'CPU —', dark: true, mono: true),
                  ],
                ),
              ],
            ),
          ),
      ),
    );
  }

  static Widget _labelled(String label, Widget knob) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      knob,
      const SizedBox(height: 1),
      Text(label, style: const TextStyle(color: Colors.white, fontSize: 8, letterSpacing: .8)),
    ],
  );

  static String _fmtTime(int frames, int sr) {
    final cs = frames * 100 ~/ sr;
    final m = cs ~/ 6000, s = cs ~/ 100 % 60, c = cs % 100;
    return '$m:${s.toString().padLeft(2, '0')}:${c.toString().padLeft(2, '0')}';
  }

  static String _fmtBpm(double b) =>
      b == b.roundToDouble() ? b.toStringAsFixed(0) : b.toStringAsFixed(1);

  void _setBpm(double value) {
    if (!ref.read(projectProvider.notifier).setBpm(value)) {
      ref.read(hintProvider.notifier).show('BPM inválido (10–522)');
    }
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.text,
    this.onTap,
    this.active = false,
    this.dark = false,
    this.mono = false,
  });
  final String text;
  final VoidCallback? onTap;
  final bool active, dark, mono;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: Colors.white,
      fontSize: 12,
      shadows: const [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
    );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: dark
              ? const Color(0x40000000)
              : Colors.white.withValues(alpha: active ? .42 : .22),
        ),
        child: Text(text, style: mono ? musianMono.merge(style) : style),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.fill,
    this.iconColor = Colors.white,
    this.iconSize = 18,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final Color? fill;
  final Color iconColor;
  final double iconSize;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fill ?? Colors.white.withValues(alpha: .2),
        boxShadow: const [BoxShadow(color: Color(0x591E003C), blurRadius: 6, offset: Offset(0, 2))],
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: .6))),
      ),
      child: Icon(icon, size: iconSize, color: iconColor),
    ),
  );
}

/// CRT time readout with phosphor glow. Tempo works like FL: drag the BPM
/// up/down to change it, double-click to type a value (Enter/Esc).
class _Visor extends StatefulWidget {
  const _Visor({required this.time, required this.bpm, required this.onBpm, required this.onAutomate});
  final String time;
  final double bpm;
  final ValueChanged<double> onBpm;

  /// Right-click "Automatizar tempo": a tempo automation clip.
  final VoidCallback onAutomate;

  @override
  State<_Visor> createState() => _VisorState();
}

class _VisorState extends State<_Visor> {
  static const _phos = Color(0xFFC9B6FF);
  static const _glow = [Shadow(color: Color(0xCCC9B6FF), blurRadius: 8)];
  bool _editing = false;
  double _dragAcc = 0, _dragStart = 0;
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  final _menu = MenuController();

  @override
  void dispose() {
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startEdit() {
    _ctl.text = _ShellToolbarState._fmtBpm(widget.bpm);
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _finish(bool commit) {
    if (!_editing) return;
    setState(() => _editing = false);
    if (commit) {
      final v = double.tryParse(_ctl.text.replaceAll(',', '.'));
      if (v != null) widget.onBpm(v);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bpmStyle = musianMono.copyWith(fontSize: 12, color: _phos.withValues(alpha: .8), shadows: _glow);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D0A14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: .15)),
        boxShadow: const [BoxShadow(color: Color(0x99753BBD), blurRadius: 14, spreadRadius: -6)],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            widget.time,
            key: const Key('visor'),
            style: musianMono.copyWith(fontSize: 22, color: _phos, shadows: _glow),
          ),
          const SizedBox(width: 8),
          if (_editing)
            SizedBox(
              width: 46,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false),
                },
                child: EditableText(
                  key: const Key('bpmField'),
                  controller: _ctl,
                  focusNode: _focus,
                  style: bpmStyle,
                  cursorColor: _phos,
                  backgroundCursorColor: Colors.transparent,
                  selectionColor: const Color(0x66753BBD),
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onSubmitted: (_) => _finish(true),
                  onTapOutside: (_) => _finish(false),
                ),
              ),
            )
          else
            MenuAnchor(
              controller: _menu,
              menuChildren: [
                MenuItemButton(
                  key: const Key('automateTempo'),
                  onPressed: widget.onAutomate,
                  child: const Text('Automatizar tempo'),
                ),
              ],
              child: MouseRegion(
              cursor: SystemMouseCursors.resizeUpDown,
              child: GestureDetector(
                key: const Key('bpm'),
                onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
                onDoubleTap: _startEdit,
                onVerticalDragStart: (_) {
                  _dragAcc = 0;
                  _dragStart = widget.bpm;
                },
                onVerticalDragUpdate: (d) {
                  _dragAcc -= d.delta.dy;
                  widget.onBpm((_dragStart + (_dragAcc / 3).roundToDouble()).clamp(10, 522));
                },
                child: Text(_ShellToolbarState._fmtBpm(widget.bpm), style: bpmStyle),
              ),
            ),
            ),
          const SizedBox(width: 3),
          Text('BPM', style: musianMono.copyWith(fontSize: 9, color: _phos.withValues(alpha: .6))),
        ],
      ),
    );
  }
}

/// FL-style hint bar: short status messages in phosphor text.
class _HintDisplay extends ConsumerWidget {
  const _HintDisplay();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hint = ref.watch(hintProvider);
    return Container(
      key: const Key('hintDisplay'),
      width: 240,
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: const Color(0x590D0A14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        hint ?? '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: musianMono.copyWith(fontSize: 10.5, color: const Color(0xFFC9B6FF)),
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.meter});
  final ValueListenable<(double, double)> meter;

  @override
  Widget build(BuildContext context) => Container(
    width: 120,
    height: 10,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: const Color(0x59000000),
      borderRadius: BorderRadius.circular(5),
    ),
    child: ValueListenableBuilder<(double, double)>(
      valueListenable: meter,
      builder: (context, v, _) {
        final level = (v.$1 > v.$2 ? v.$1 : v.$2).clamp(0.0, 1.0);
        return Align(
          alignment: Alignment.centerLeft,
          child: ClipRect(
            child: Align(
              key: const Key('masterMeter'),
              alignment: Alignment.centerLeft,
              widthFactor: level,
              child: const SizedBox(
                width: 120,
                height: 10,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF9EE6A8), Color(0xFFF2C230), Color(0xFFF26A1B)],
                      stops: [0, .8, 1],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Toolbar "Pattern N ▾": click lists the patterns (+ "Novo pattern"), the
/// mouse wheel steps through them, F2 (focused) or [patternRenameRequestProvider]
/// renames the current one inline.
class PatternPicker extends ConsumerStatefulWidget {
  const PatternPicker({super.key});

  @override
  ConsumerState<PatternPicker> createState() => _PatternPickerState();
}

class _PatternPickerState extends ConsumerState<PatternPicker> {
  final _focus = FocusNode(debugLabel: 'patternPicker');
  final _fieldFocus = FocusNode(debugLabel: 'patternName');
  final _ctl = TextEditingController();
  final _menu = MenuController();
  bool _editing = false;

  Patterns get _pats => ref.read(patternsProvider.notifier);

  @override
  void initState() {
    super.initState();
    _fieldFocus.addListener(() {
      if (_editing && !_fieldFocus.hasFocus) _finish(true);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _fieldFocus.dispose();
    _ctl.dispose();
    super.dispose();
  }

  void _startEdit() {
    if (_menu.isOpen) _menu.close();
    _ctl.text = ref.read(patternsProvider).currentPattern.name;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fieldFocus.requestFocus());
  }

  void _finish(bool commit) {
    if (!_editing) return;
    setState(() => _editing = false);
    if (commit) _pats.rename(ref.read(patternsProvider).current, _ctl.text);
    _focus.requestFocus();
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      _pats.step(e.scrollDelta.dy > 0 ? 1 : -1);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(patternRenameRequestProvider, (_, _) => _startEdit());
    final s = ref.watch(patternsProvider);
    final cur = s.currentPattern;
    const style = TextStyle(
      color: Colors.white,
      fontSize: 12,
      shadows: [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
    );
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Focus(
      focusNode: _focus,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.f2 && !_editing) {
          _startEdit();
          return KeyEventResult.handled;
        }
        if (_editing && e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
          _finish(false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MenuAnchor(
        controller: _menu,
        menuChildren: [
          for (final x in s.patterns)
            MenuItemButton(
              key: Key('patternItem${x.id}'),
              onPressed: () => _pats.select(x.id),
              child: Text(x.id == s.current ? '• ${x.name}' : x.name),
            ),
          const MenuSeparator(),
          MenuItemButton(
            onPressed: _pats.create,
            shortcut: const SingleActivator(LogicalKeyboardKey.f4),
            child: const Text('Novo pattern'),
          ),
        ],
        child: Listener(
          onPointerSignal: _wheel,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => ref
                .read(hintProvider.notifier)
                .show('Pattern: clique para escolher, roda do mouse troca, F2 renomeia, F4 novo'),
            onExit: (_) => ref.read(hintProvider.notifier).clear(),
            child: GestureDetector(
              key: const Key('patternPicker'),
              onTap: () {
                if (_editing) return;
                _focus.requestFocus();
                _menu.isOpen ? _menu.close() : _menu.open();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                constraints: const BoxConstraints(minWidth: 90),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: Colors.white.withValues(alpha: _focus.hasFocus ? .32 : .22),
                ),
                child: _editing
                    ? SizedBox(
                        width: 120,
                        child: EditableText(
                          key: const Key('patternNameField'),
                          controller: _ctl,
                          focusNode: _fieldFocus,
                          style: style,
                          cursorColor: p.accent,
                          backgroundCursorColor: Colors.transparent,
                          selectionColor: p.accent.withValues(alpha: .35),
                          maxLines: 1,
                          onSubmitted: (_) => _finish(true),
                        ),
                      )
                    : Text('${cur.name} ▾', style: style),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
