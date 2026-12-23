import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';

const double kPianoKeyboardWidth = 56;

/// Vertical piano keyboard (pitch 127 on top); clicking a key previews it.
class PianoKeyboard extends ConsumerWidget {
  const PianoKeyboard({super.key, required this.onPreview, this.names = const {}});

  /// Pitch -> name written on its key (the pads of Drum Pads).
  final Map<int, String> names;
  final void Function(int pitch) onPreview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final view = ref.watch(pianoRollViewProvider);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => ref.read(hintProvider.notifier).show('Clique numa tecla para ouvir a nota'),
      child: Listener(
        key: const Key('prKeyboard'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => onPreview(view.yToPitch(e.localPosition.dy)),
        child: ClipRect(
          child: CustomPaint(
            size: const Size(kPianoKeyboardWidth, double.infinity),
            painter: _KeysPainter(view, p, names),
          ),
        ),
      ),
    );
  }
}

class _KeysPainter extends CustomPainter {
  _KeysPainter(this.v, this.p, this.names);
  final Map<int, String> names;
  final PianoRollView v;
  final MusianPalette p;

  @override
  void paint(Canvas canvas, Size size) {
    final white = Color.lerp(p.base, const Color(0xFFFFFFFF), .85)!;
    final black = Color.lerp(p.base, const Color(0xFF000000), .8)!;
    final line = Paint()..color = p.gridLine;
    final top = v.yToPitch(0);
    final bottom = v.yToPitch(size.height);
    for (var pitch = top; pitch >= bottom; pitch--) {
      final y = v.pitchToY(pitch);
      final r = Rect.fromLTWH(0, y, size.width, v.keyHeight);
      final b = isBlackKey(pitch);
      canvas.drawRect(b ? Rect.fromLTWH(0, y, size.width * .62, v.keyHeight) : r,
          Paint()..color = b ? black : white);
      if (b) {
        canvas.drawRect(Rect.fromLTWH(size.width * .62, y, size.width * .38, v.keyHeight),
            Paint()..color = white);
      }
      if (rowOutOfScale(v, pitch)) {
        canvas.drawRect(r, Paint()..color = p.base.withValues(alpha: .45));
      }
      canvas.drawLine(Offset(0, y + v.keyHeight), Offset(size.width, y + v.keyHeight), line);
      if (names[pitch] case final name?) {
        final tp = TextPainter(
          text: TextSpan(text: name, style: TextStyle(fontSize: 8, color: b ? Colors.white : Colors.black)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: size.width * (b ? .62 : 1) - 4);
        tp.paint(canvas, Offset(2, y + (v.keyHeight - tp.height) / 2));
      } else if (pitch % 12 == 0) {
        final tp = TextPainter(
          text: TextSpan(
            text: noteName(pitch),
            style: TextStyle(fontSize: 9, color: pitch == kRootPitch ? p.accent : p.textMuted),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(size.width - tp.width - 3, y + (v.keyHeight - tp.height) / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_KeysPainter old) => old.v != v || old.p != p || !mapEquals(old.names, names);
}
