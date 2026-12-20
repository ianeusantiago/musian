import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/audio_editor.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../controls/musian_dialog.dart';
import 'waveform_view.dart';

/// Title of the audio editor window.
String audioEditorWindowTitle(WidgetRef ref) {
  final m = ref.watch(audioEditorProvider);
  if (m == null) return 'Editor de áudio';
  return 'Editor de áudio — ${m.dirty ? '• ' : ''}${m.name}';
}

/// FL Edison basics: toolbar of ops, ruler, waveform, status line; the
/// "Aplicar alterações?" panel on close with changes. Keys while focused:
/// Espaço preview, Ctrl+Z/Ctrl+Y editor undo/redo, Delete Apagar, Ctrl+A all.
class AudioEditorBody extends ConsumerStatefulWidget {
  const AudioEditorBody({super.key});

  @override
  ConsumerState<AudioEditorBody> createState() => _AudioEditorBodyState();
}

class _AudioEditorBodyState extends ConsumerState<AudioEditorBody> {
  final _focus = FocusNode(debugLabel: 'audio-editor');
  final _gain = TextEditingController(text: '0');
  final _gainFocus = FocusNode(debugLabel: 'audio-editor-gain');

  AudioEditor get _ed => ref.read(audioEditorProvider.notifier);

  @override
  void initState() {
    super.initState();
    _gainFocus.addListener(() {
      if (!_gainFocus.hasFocus) _commitGain();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(audioEditorProvider) != null) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _gain.dispose();
    _gainFocus.dispose();
    super.dispose();
  }

  void _commitGain() {
    final v = double.tryParse(_gain.text.trim().replaceAll(',', '.'));
    if (v != null) _ed.setGainDb(v);
    final g = ref.read(audioEditorProvider)?.gainDb ?? 0;
    _gain.text = _fmtDb(g);
  }

  static String _fmtDb(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final m = ref.read(audioEditorProvider);
    if (m == null) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final k = e.logicalKey;
    if (m.prompting) {
      // The prompt is modal: editor keys must not reach the shell either.
      if (k == LogicalKeyboardKey.escape) {
        _ed.cancelPrompt();
        return KeyEventResult.handled;
      }
      final swallow = (!ctrl && (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.delete)) ||
          (ctrl &&
              (k == LogicalKeyboardKey.keyZ || k == LogicalKeyboardKey.keyY || k == LogicalKeyboardKey.keyA));
      return swallow ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored; // the gain field types
    if (!ctrl && k == LogicalKeyboardKey.space) {
      if (e is KeyDownEvent) _ed.togglePreview();
      return KeyEventResult.handled;
    }
    if (!ctrl && k == LogicalKeyboardKey.delete) {
      _ed.apply(EditOp.delete);
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.keyZ) {
      _ed.undo();
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.keyY) {
      _ed.redo();
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.keyA) {
      _ed.selectAll();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = ref.watch(audioEditorProvider);
    if (m == null) {
      return Center(child: Text('Nenhum áudio aberto', style: TextStyle(color: p.textMuted)));
    }
    ref.listen(audioEditorProvider.select((x) => x?.prompting ?? false), (_, on) {
      if (on) _focus.requestFocus(); // keys go to the editor (and stop there)
    });
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    Widget op(String key, String label, int o) =>
        _ToolButton(key: Key(key), label: label, enabled: _ed.canApply(o), onTap: () => _ed.apply(o));
    final idle = !m.busy && !m.prompting;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: Stack(children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
            child: Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              _ToolButton(
                  key: const Key('ae-play'),
                  label: m.previewing ? '■' : '▶',
                  active: m.previewing,
                  enabled: idle,
                  onTap: _ed.togglePreview),
              _ToolButton(
                  key: const Key('ae-loop'),
                  label: 'Loop',
                  active: m.loop,
                  enabled: true,
                  onTap: () => _ed.setLoop(!m.loop)),
              const SizedBox(width: 6),
              op('ae-crop', 'Cortar', EditOp.crop),
              op('ae-delete', 'Apagar', EditOp.delete),
              op('ae-silence', 'Silenciar', EditOp.silence),
              op('ae-normalize', 'Normalizar', EditOp.normalize),
              op('ae-fadein', 'Fade in', EditOp.fadeIn),
              op('ae-fadeout', 'Fade out', EditOp.fadeOut),
              op('ae-reverse', 'Inverter', EditOp.reverse),
              op('ae-gain', 'Ganho', EditOp.gain),
              SizedBox(
                width: 46,
                height: 22,
                child: TextField(
                  key: const Key('ae-gain-field'),
                  controller: _gain,
                  focusNode: _gainFocus,
                  style: musianMono.copyWith(fontSize: 11, color: p.text),
                  textAlign: TextAlign.right,
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    border: OutlineInputBorder(borderSide: BorderSide(color: p.gridLine)),
                  ),
                  onSubmitted: (_) {
                    _commitGain();
                    _focus.requestFocus();
                  },
                ),
              ),
              Text('dB', style: TextStyle(fontSize: 11, color: p.textMuted)),
              const SizedBox(width: 6),
              _ToolButton(
                  key: const Key('ae-undo'), label: 'Desfazer', enabled: idle && m.canUndo, onTap: _ed.undo),
              _ToolButton(
                  key: const Key('ae-redo'), label: 'Refazer', enabled: idle && m.canRedo, onTap: _ed.redo),
              const SizedBox(width: 6),
              _ToolButton(
                  key: const Key('ae-apply'),
                  label: 'Aplicar',
                  primary: true,
                  enabled: idle && m.dirty,
                  onTap: _ed.applyChanges),
            ]),
          ),
          SizedBox(
            height: 18,
            child: CustomPaint(
                painter: _RulerPainter(m, bpm, p.textMuted, p.gridLine), size: Size.infinite),
          ),
          Expanded(
            child: ColoredBox(
              color: p.contentAlt,
              child: WaveformView(onFocus: _focus.requestFocus),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              _status(m),
              key: const Key('ae-status'),
              style: musianMono.copyWith(fontSize: 10, color: p.textMuted),
            ),
          ),
        ]),
        if (m.prompting)
          Positioned.fill(
            child: ColoredBox(
              color: const Color(0x33000000),
              child: MusianDialog(
                    key: const Key('ae-prompt'),
                    title: 'Aplicar alterações?',
                    message: '"${m.name}" tem edições não aplicadas.',
                    actions: [
                      ('Aplicar', _ed.applyChanges),
                      ('Descartar', _ed.closeNow),
                      ('Cancelar', _ed.cancelPrompt),
                    ],
              ),
            ),
          ),
      ]),
    );
  }

  static String _secs(int frames, int rate) => (frames / math.max(1, rate)).toStringAsFixed(3);

  String _status(AudioEditorModel m) {
    final s = m.selection;
    final sel = s == null
        ? 'Cursor ${_secs(m.cursor, m.rate)} s'
        : 'Seleção ${_secs(s.start, m.rate)}–${_secs(s.end, m.rate)} s';
    final ch = m.channels == 1 ? 'mono' : 'estéreo';
    return '$sel   |   ${_secs(m.length, m.rate)} s   ${m.rate} Hz $ch';
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter(this.m, this.bpm, this.text, this.line);
  final AudioEditorModel m;
  final double bpm;
  final Color text, line;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || m.viewFrames <= 0) return;
    final secs = m.viewFrames / m.rate;
    // Seconds: a step giving ~80 px between labels.
    const steps = [0.001, 0.005, 0.01, 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0, 30.0, 60.0];
    final want = secs * 80 / size.width;
    final step = steps.firstWhere((x) => x >= want, orElse: () => 60.0);
    final t0 = m.viewStart / m.rate;
    final paint = Paint()..color = line;
    for (var t = (t0 / step).ceil() * step; t <= t0 + secs; t += step) {
      final x = (t - t0) / secs * size.width;
      canvas.drawLine(Offset(x, size.height - 5), Offset(x, size.height), paint);
      _label(canvas, '${t.toStringAsFixed(step < 0.01 ? 3 : (step < 1 ? 2 : 0))}s', Offset(x + 2, 1));
    }
    // Bars at the project BPM (4/4), along the bottom edge.
    if (bpm > 0) {
      final bar = 240 / bpm;
      if (secs / bar <= size.width / 6) {
        final bp = Paint()..color = text.withValues(alpha: .5);
        for (var b = (t0 / bar).ceil(); b * bar <= t0 + secs; b++) {
          final x = (b * bar - t0) / secs * size.width;
          canvas.drawLine(Offset(x, size.height - 2), Offset(x, size.height), bp);
          if (secs / bar <= size.width / 60) _label(canvas, '${b + 1}', Offset(x + 2, 9), small: true);
        }
      }
    }
  }

  void _label(Canvas canvas, String s, Offset at, {bool small = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: musianMono.copyWith(fontSize: small ? 7 : 8, color: text)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_RulerPainter old) => !identical(old.m, m) || old.bpm != bpm;
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.active = false,
    this.primary = false,
  });
  final String label;
  final VoidCallback onTap;
  final bool enabled, active, primary;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final bg = primary ? p.accent : (active ? p.accent.withValues(alpha: .35) : p.content);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Opacity(
          opacity: enabled ? 1 : .4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(label,
                style: TextStyle(fontSize: 11, color: primary ? Colors.white : p.text)),
          ),
        ),
      ),
    );
  }
}
