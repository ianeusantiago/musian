import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';

/// Desktop (FL-style) menu pieces: compact rows, no ripples, no mobile
/// radio buttons, checkboxes or fat sliders.

/// Small leading mark for a selectable menu row: a dot for one-of-many
/// choices, a tick in a square for on/off options.
class MenuMark extends StatelessWidget {
  const MenuMark.radio(this.on, {super.key}) : square = false;
  const MenuMark.check(this.on, {super.key}) : square = true;
  final bool on;
  final bool square;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final color = DefaultTextStyle.of(context).style.color ?? p.text;
    return SizedBox(
      width: 14,
      height: 14,
      child: Center(
        child: square
            ? Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(color: color.withValues(alpha: .7)),
                ),
                child: on
                    ? Text('✓', textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 9, height: 1.1, color: color))
                    : null,
              )
            : (on
                ? Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  )
                : null),
      ),
    );
  }
}

/// Muted section caption inside a menu ("TEMA").
class MenuCaption extends StatelessWidget {
  const MenuCaption(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(fontSize: 9, letterSpacing: 1, color: p.textMuted),
      ),
    );
  }
}

/// Hairline separator between menu groups.
class MenuSeparator extends StatelessWidget {
  const MenuSeparator({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Container(height: 1, margin: const EdgeInsets.symmetric(vertical: 3), color: p.gridLine);
  }
}

/// Thin desktop slider: 3 px track, small square thumb, value in mono.
class ThinSlider extends StatelessWidget {
  const ThinSlider({super.key, required this.value, required this.onChanged, this.width = 150});
  final double value;
  final ValueChanged<double> onChanged;
  final double width;

  void _set(double dx) => onChanged((dx / width).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = value.clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (d) => _set(d.localPosition.dx),
      onHorizontalDragUpdate: (d) => _set(d.localPosition.dx),
      child: SizedBox(
        width: width,
        height: 16,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Container(height: 3, decoration: BoxDecoration(
              color: p.gridLine, borderRadius: BorderRadius.circular(2))),
            Container(width: width * v, height: 3, decoration: BoxDecoration(
              color: p.accent, borderRadius: BorderRadius.circular(2))),
            Positioned(
              left: (width - 10) * v,
              child: Container(
                width: 10,
                height: 12,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(color: p.accent),
                  boxShadow: const [BoxShadow(color: Color(0x40140032), blurRadius: 2)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
