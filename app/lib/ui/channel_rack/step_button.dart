import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';

const double kStepWidth = 17;
const double kStepHeight = 20;
const double kStepGap = 2;

/// Extra space between 4-step groups.
const double kStepGroupGap = 4;

/// Left edge of step [i] inside a step strip.
double stepLeft(int i) => i * (kStepWidth + kStepGap) + (i ~/ 4) * kStepGroupGap;

/// Width of a strip of [n] steps.
double stepStripWidth(int n) => n == 0 ? 0 : stepLeft(n - 1) + kStepWidth;

/// Step index under [dx] (strip-local), or null between/outside steps.
int? stepAt(double dx, int n) {
  for (var i = 0; i < n; i++) {
    final l = stepLeft(i);
    if (dx >= l - kStepGap / 2 && dx < l + kStepWidth + kStepGap / 2) return i;
  }
  return null;
}

/// Nearest step to [dx] (strip-local), clamped to 0..n-1 (Graph Editor).
int stepNearest(double dx, int n) {
  var best = 0;
  var d = double.infinity;
  for (var i = 0; i < n; i++) {
    final e = (dx - (stepLeft(i) + kStepWidth / 2)).abs();
    if (e < d) {
      d = e;
      best = i;
    }
  }
  return best;
}

/// One FL-style step pad: alternating shade per 4-step group, accent when on.
class StepButton extends StatelessWidget {
  const StepButton({super.key, required this.index, required this.on});
  final int index;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final odd = (index ~/ 4).isOdd;
    final off = odd ? Color.lerp(p.stepOff, p.text, .12)! : p.stepOff;
    return Container(
      width: kStepWidth,
      height: kStepHeight,
      decoration: BoxDecoration(
        color: on ? p.stepOn : off,
        borderRadius: BorderRadius.circular(3),
        boxShadow: on ? [BoxShadow(color: p.stepOn.withValues(alpha: .5), blurRadius: 3)] : null,
      ),
    );
  }
}
