import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../theme/musian_theme.dart';
import '../controls/prompts.dart';

/// A track delay set by hand.
const kDelayBlue = Color(0xFF3C8BE0);

String delayText(double ms) => '${ms.toStringAsFixed(ms == ms.roundToDouble() ? 0 : 1)} ms';

/// "12,5", "12.5 ms" → 12.5; null when it is not a number.
double? parseDelay(String s) =>
    double.tryParse(s.toLowerCase().replaceFirst(RegExp(r'\s*ms\s*$'), '').trim().replaceFirst(',', '.'));

/// Asks for the delay of insert [i] in ms.
Future<void> showDelayPrompt(BuildContext context, WidgetRef ref, int i) async {
  final mixer = ref.read(mixerProvider.notifier), hint = ref.read(hintProvider.notifier);
  final now = ref.read(mixerProvider)[i].delayMs;
  final text = await showTextPrompt(context,
      title: 'Atraso da faixa',
      message: 'Em milissegundos, de 0 a ${kMaxDelayMs.round()}.',
      initial: now == now.roundToDouble() ? '${now.round()}' : '$now',
      action: 'Aplicar');
  if (text == null) return;
  final ms = parseDelay(text);
  if (ms == null || !ms.isFinite) return hint.show('Digite um número de 0 a ${kMaxDelayMs.round()}');
  mixer.setDelay(i, ms);
}

/// Clock of a strip: grey without delay, blue with one. Vertical drag 0.5 ms
/// per pixel, wheel 1 ms (Shift: a tenth of either), double-click to type.
class DelayButton extends ConsumerStatefulWidget {
  const DelayButton({super.key, required this.insert, required this.size});
  final int insert;
  final Size size;

  @override
  ConsumerState<DelayButton> createState() => _DelayButtonState();
}

class _DelayButtonState extends ConsumerState<DelayButton> {
  LiveDrag<double>? _drag;
  double _at = 0;
  bool _join = false;

  Mixer get _mx => ref.read(mixerProvider.notifier);
  LiveParam<double> get _param => _mx.delayParam(widget.insert);
  double get _step => HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1;

  @override
  void dispose() {
    _drag?.endLater();
    super.dispose();
  }

  void _show(double ms) => ref.read(hintProvider.notifier).show('Atraso da faixa: ${delayText(ms)}');

  void _up() {
    _drag?.end();
    _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final i = widget.insert;
    final ms = ref.watch(mixerProvider.select((l) => l[i].delayMs));
    final on = ms > 0;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      onEnter: (_) => ref.read(hintProvider.notifier).tip(
          'Atraso da faixa: ${delayText(ms)}  |  Arraste ou roda: ajustar  |  Duplo clique: digitar'),
      onExit: (_) {
        _join = false;
        ref.read(hintProvider.notifier).clear();
      },
      child: Listener(
        onPointerDown: (e) {
          if (e.buttons != kPrimaryButton) return;
          _drag = _mx.beginDrag(_param);
          _at = ms;
          _join = false;
        },
        onPointerMove: (e) {
          final drag = _drag;
          if (!mounted || drag == null || !drag.active) return;
          _at = (_at - e.localDelta.dy * 0.5 * _step).clamp(0.0, kMaxDelayMs);
          final x = (_at * 10).round() / 10;
          drag.set(x);
          _show(x);
        },
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        onPointerSignal: (e) {
          if (e is! PointerScrollEvent) return;
          // Shift turns the wheel sideways on Windows.
          final dy = e.scrollDelta.dy != 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
          if (dy == 0) return;
          GestureBinding.instance.pointerSignalResolver.register(e, (_) {
            final now = ref.read(mixerProvider)[i].delayMs;
            final x = ((now + (dy < 0 ? _step : -_step)).clamp(0.0, kMaxDelayMs) * 10).round() / 10;
            _mx.nudge(_param, x, join: _join);
            _join = true;
            _show(x);
          });
        },
        child: GestureDetector(
          key: Key('mixDelay$i'),
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () => showDelayPrompt(context, ref, i),
          child: Container(
            width: widget.size.width,
            height: widget.size.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: p.contentAlt,
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: p.gridLine),
            ),
            child: Icon(Icons.schedule, size: 10, color: on ? kDelayBlue : p.textMuted),
          ),
        ),
      ),
    );
  }
}
