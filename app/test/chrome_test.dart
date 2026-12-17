import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/theme/musian_palette.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/chrome/glass_panel.dart';
import 'package:musian/ui/chrome/pcb_painter.dart';

Widget _host(double intensity) => ProviderScope(
      overrides: [
        settingsProvider.overrideWith(() => _Fixed(intensity)),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: const [MusianPalette.smoke]),
        home: const Scaffold(body: GlassPanel(child: SizedBox(width: 50))),
      ),
    );

class _Fixed extends SettingsNotifier {
  _Fixed(this.v);
  final double v;
  @override
  MusianSettings build() => MusianSettings(glassIntensity: v);
}

void main() {
  const size = Size(1200, 800);

  test('deterministic per seed, differs across seeds', () {
    final a = generatePcb(size, 7), b = generatePcb(size, 7);
    expect(a.traces, b.traces);
    expect(a.vias, b.vias);
    expect(a.chips, b.chips);
    expect(generatePcb(size, 8).traces, isNot(a.traces));
    expect(a.chips.length, 9);
    expect(a.traces.length, greaterThan(40));
  });

  test('segments are multiples of 45 degrees and points in bounds', () {
    final l = generatePcb(size, 3);
    for (final t in l.traces) {
      for (var i = 1; i < t.length; i++) {
        final d = t[i] - t[i - 1];
        if (d == Offset.zero) continue;
        final deg = math.atan2(d.dy, d.dx) * 180 / math.pi;
        expect((deg / 45) - (deg / 45).roundToDouble(), closeTo(0, 1e-9));
      }
      for (final p in t) {
        expect(p.dx, inInclusiveRange(-12, size.width + 12));
        expect(p.dy, inInclusiveRange(-12, size.height + 12));
      }
    }
    for (final c in l.chips) {
      expect(c.left, greaterThanOrEqualTo(0));
      expect(c.top, greaterThanOrEqualTo(0));
    }
  });

  test('large layout is not a periodic tile', () {
    const big = Size(2400, 1400);
    final l = generatePcb(big, 11);
    Set<Offset> half(bool left) => {
          for (final t in l.traces)
            for (final p in t)
              if ((p.dx < big.width / 2) == left)
                Offset(left ? p.dx : p.dx - big.width / 2, p.dy)
        };
    expect(half(true), isNot(half(false)));
  });

  testWidgets('GlassPanel: no BackdropFilter at intensity 0', (t) async {
    await t.pumpWidget(_host(0));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('GlassPanel: exactly one BackdropFilter at intensity 1',
      (t) async {
    await t.pumpWidget(_host(1));
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('PcbBackground repaints with new palette on theme switch',
      (t) async {
    Widget app(MusianPalette p) => MaterialApp(
          theme: ThemeData(extensions: [p]),
          home: const SizedBox(
              width: 400, height: 300, child: PcbBackground()),
        );
    Object? pic() => t
        .widgetList<CustomPaint>(find.descendant(
            of: find.byType(PcbBackground), matching: find.byType(CustomPaint)))
        .map((c) => (c.painter as dynamic)?.pic)
        .firstWhere((e) => e != null);
    await t.pumpWidget(app(MusianPalette.labWhite));
    final a = pic();
    await t.pumpWidget(app(MusianPalette.smoke));
    await t.pumpAndSettle();
    expect(pic(), isNot(same(a)));
  });
}
