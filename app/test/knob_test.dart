import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/ui/controls/knob.dart';

Widget _host(double initial, ValueChanged<double> sink,
    {String? label, double def = 0.5}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: StatefulBuilder(
          builder: (c, set) => Knob(
            key: const Key('k'),
            value: initial,
            defaultValue: def,
            label: label,
            onChanged: (v) {
              initial = v;
              sink(v);
              set(() {});
            },
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('drag up 100px from 0.5 -> 1.0, clamps, drag down -> 0.0',
      (t) async {
    var v = 0.5;
    await t.pumpWidget(_host(0.5, (x) => v = x));
    await t.drag(find.byKey(const Key('k')), const Offset(0, -100));
    expect(v, closeTo(1.0, 1e-6));
    await t.drag(find.byKey(const Key('k')), const Offset(0, -50));
    expect(v, closeTo(1.0, 1e-6));
    await t.drag(find.byKey(const Key('k')), const Offset(0, 300));
    expect(v, closeTo(0.0, 1e-6));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
  });

  testWidgets('double tap resets to default', (t) async {
    var v = 0.9;
    await t.pumpWidget(_host(0.9, (x) => v = x, def: 0.25));
    final c = t.getCenter(find.byKey(const Key('k')));
    await t.tapAt(c);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(c);
    await t.pumpAndSettle();
    expect(v, 0.25);
  });

  testWidgets('label rendered', (t) async {
    await t.pumpWidget(_host(0.5, (_) {}, label: 'CUTOFF'));
    expect(find.text('CUTOFF'), findsOneWidget);
  });

  testWidgets('scroll wheel changes by 2%', (t) async {
    var v = 0.5;
    await t.pumpWidget(_host(0.5, (x) => v = x));
    final p = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(
        p.hover(t.getCenter(find.byKey(const Key('k')))));
    await t.sendEventToBinding(p.scroll(const Offset(0, -10)));
    expect(v, closeTo(0.52, 1e-6));
  });

  test('angleFor', () {
    expect(Knob.angleFor(0), closeTo(-135 * math.pi / 180, 1e-9));
    expect(Knob.angleFor(1), closeTo(135 * math.pi / 180, 1e-9));
    expect(Knob.angleFor(0.5), closeTo(0, 1e-9));
  });
}
