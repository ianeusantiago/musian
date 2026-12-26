import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/windows/internal_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

const ws = Size(1000, 700);

void main() {
  late ProviderContainer c;
  setUp(() {
    c = ProviderContainer();
    addTearDown(c.dispose);
  });
  WindowManager m() => c.read(windowManagerProvider.notifier);
  List<WindowState> s() => c.read(windowManagerProvider);

  test('open twice keeps one instance and fronts it', () {
    m().open(WindowKind.mixer);
    m().open(WindowKind.channelRack);
    m().open(WindowKind.mixer);
    expect(s().map((w) => w.kind),
        [WindowKind.channelRack, WindowKind.mixer]);
    expect(s().last.rect.size, const Size(960, 560));
  });

  test('toggle on top closes; on covered fronts', () {
    m().open(WindowKind.mixer);
    m().open(WindowKind.pianoRoll);
    m().toggle(WindowKind.mixer);
    expect(s().last.kind, WindowKind.mixer);
    m().toggle(WindowKind.mixer);
    expect(s().map((w) => w.kind), [WindowKind.pianoRoll]);
  });

  test('move clamps so 40px of title bar stays inside', () {
    m().open(WindowKind.channelRack);
    m().move(WindowKind.channelRack, const Offset(5000, 5000), ws);
    var r = s().single.rect;
    expect(r.left, lessThanOrEqualTo(ws.width - 40));
    expect(r.top, lessThanOrEqualTo(ws.height - 40));
    m().move(WindowKind.channelRack, const Offset(-9000, -9000), ws);
    r = s().single.rect;
    expect(r.right, greaterThanOrEqualTo(40));
    expect(r.top, greaterThanOrEqualTo(0));
  });

  test('resize clamps to minimum', () {
    m().open(WindowKind.channelRack);
    m().resize(WindowKind.channelRack, const Size(10, 10), ws);
    expect(s().single.rect.size, const Size(240, 140));
  });

  test('toggleMaximize fills workspace and restores', () {
    m().open(WindowKind.pianoRoll);
    final before = s().single.rect;
    m().toggleMaximize(WindowKind.pianoRoll, ws);
    expect(s().single.rect, Offset.zero & ws);
    expect(s().single.maximized, isTrue);
    m().toggleMaximize(WindowKind.pianoRoll, ws);
    expect(s().single.rect, before);
    expect(s().single.maximized, isFalse);
  });

  testWidgets('InternalWindow opens, drags, closes', (t) async {
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: musianTheme(MusianThemeId.labWhite),
        home: const Scaffold(
          body: Stack(children: [
            InternalWindow(
              kind: WindowKind.channelRack,
              title: 'Channel rack',
              child: Text('body'),
            ),
          ]),
        ),
      ),
    ));
    expect(find.text('body'), findsNothing);
    m().open(WindowKind.channelRack);
    await t.pumpAndSettle();
    expect(find.text('body'), findsOneWidget);
    final x0 = s().single.rect.left;
    await t.drag(find.byKey(const Key('window-title')), const Offset(30, 0));
    await t.pumpAndSettle();
    expect(s().single.rect.left, greaterThan(x0));
    await t.tap(find.byKey(const Key('win-close')), warnIfMissed: true);
    await t.pumpAndSettle();
    expect(s(), isEmpty);
    expect(find.text('body'), findsNothing);
  });

  Future<void> pumpWs(WidgetTester t, {double w = 1000, double h = 700}) =>
      t.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: musianTheme(MusianThemeId.labWhite),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: w,
                height: h,
                child: const WindowWorkspace(
                  background: SizedBox.expand(),
                  windows: {
                    WindowKind.channelRack: WindowSpec(
                        title: 'Rack', child: Text('rack-body')),
                    WindowKind.mixer:
                        WindowSpec(title: 'Mixer', child: Text('mixer-body')),
                  },
                ),
              ),
            ),
          ),
        ),
      ));

  testWidgets('resize handle drag grows window', (t) async {
    await pumpWs(t);
    m().open(WindowKind.channelRack);
    await t.pumpAndSettle();
    await t.drag(
        find.byKey(const Key('resize-channelRack')), const Offset(50, 30));
    await t.pumpAndSettle();
    expect(s().single.rect.width, greaterThan(560));
    expect(s().single.rect.height, greaterThan(220));
  });

  testWidgets('minimize hides window, open restores it', (t) async {
    await pumpWs(t);
    m().open(WindowKind.channelRack);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('win-min')));
    await t.pumpAndSettle();
    expect(s().single.minimized, isTrue);
    expect(find.text('rack-body'), findsNothing);
    m().open(WindowKind.channelRack);
    await t.pumpAndSettle();
    expect(find.text('rack-body'), findsOneWidget);
  });

  testWidgets('focus reorders paint order; close and re-open', (t) async {
    await pumpWs(t);
    m().open(WindowKind.channelRack);
    m().open(WindowKind.mixer);
    await t.pumpAndSettle();
    bool rackAbove() {
      final all = find.byType(InternalWindow).evaluate().toList();
      final ids = all.map((e) => (e.widget as InternalWindow).kind).toList();
      return ids.indexOf(WindowKind.channelRack) >
          ids.indexOf(WindowKind.mixer);
    }

    expect(rackAbove(), isFalse);
    m().focus(WindowKind.channelRack);
    await t.pumpAndSettle();
    expect(rackAbove(), isTrue);

    m().close(WindowKind.mixer);
    await t.pump();
    expect(find.byType(InternalWindow), findsNWidgets(2)); // still animating
    final closing = find.ancestor(
        of: find.text('mixer-body'), matching: find.byType(IgnorePointer)).first;
    expect(t.widget<IgnorePointer>(closing).ignoring, isTrue);
    final live = find.ancestor(
        of: find.text('rack-body'), matching: find.byType(IgnorePointer)).first;
    expect(t.widget<IgnorePointer>(live).ignoring, isFalse);
    await t.pumpAndSettle();
    expect(find.text('mixer-body'), findsNothing);
    expect(find.byType(InternalWindow), findsOneWidget);
    m().open(WindowKind.mixer);
    await t.pumpAndSettle();
    expect(find.text('mixer-body'), findsOneWidget);
  });

  testWidgets('every window opens in sight, however small the workspace', (t) async {
    const ws = Size(701, 434);
    await pumpWs(t, w: ws.width, h: ws.height);
    bool inside(Rect r) => r.left >= 0 && r.top >= 0 && r.right <= ws.width && r.bottom <= ws.height;
    for (final k in WindowKind.values) {
      if (k == WindowKind.export) continue;
      m().open(k);
      expect(inside(s().last.rect), isTrue, reason: '$k ${s().last.rect}');
      m().close(k);
    }
    m()
      ..openEffect(1, 0, size: const Size(760, 420))
      ..openEffect(1, 1, size: const Size(900, 500))
      ..openSynth(1)
      ..openInstrument(2, const Size(800, 500))
      ..openInstrument(3, const Size(900, 460))
      ..openChannelSettings(1)
      ..openAutomation(1);
    for (final w in s()) {
      expect(inside(w.rect), isTrue, reason: '${w.kind} ${w.rect}');
    }
    m().closeAll();
    await t.pumpAndSettle();
  });

  testWidgets('a window that was in sight stays so when the workspace shrinks, and comes back', (t) async {
    t.view
      ..physicalSize = const Size(1200, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await pumpWs(t, w: 1100, h: 700);
    m().open(WindowKind.mixer);
    m().move(WindowKind.mixer, const Offset(50, 0), const Size(1100, 700));
    final before = s().single.rect;
    await t.pumpAndSettle();
    await pumpWs(t, w: 701, h: 434);
    await t.pumpAndSettle();
    expect(s().single.rect, const Rect.fromLTWH(0, 0, 701, 434));
    await pumpWs(t, w: 1100, h: 700);
    await t.pumpAndSettle();
    expect(s().single.rect, before);
  });

  testWidgets('a maximized window is restored in sight after the workspace shrank', (t) async {
    t.view
      ..physicalSize = const Size(1200, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await pumpWs(t, w: 1100, h: 700);
    m().open(WindowKind.mixer);
    final before = s().single.rect;
    m().toggleMaximize(WindowKind.mixer, m().workspace);
    await t.pumpAndSettle();
    await pumpWs(t, w: 701, h: 434);
    await t.pumpAndSettle();
    m().toggleMaximize(WindowKind.mixer, m().workspace);
    expect(s().single.rect, const Rect.fromLTWH(0, 0, 701, 434));
    expect(s().single.maximized, isFalse);
    await pumpWs(t, w: 1100, h: 700);
    await t.pumpAndSettle();
    expect(s().single.rect, before);
  });

  testWidgets('clampAll after workspace shrinks', (t) async {
    await pumpWs(t);
    m().open(WindowKind.mixer);
    m().move(WindowKind.mixer, const Offset(500, 0), const Size(1000, 700));
    m().open(WindowKind.pianoRoll);
    m().toggleMaximize(WindowKind.pianoRoll, const Size(1000, 700));
    await t.pumpAndSettle();
    await pumpWs(t, w: 500, h: 300);
    await t.pumpAndSettle();
    final mixer = s().firstWhere((w) => w.kind == WindowKind.mixer);
    expect(mixer.rect.left, lessThanOrEqualTo(460));
    final pr = s().firstWhere((w) => w.kind == WindowKind.pianoRoll);
    expect(pr.rect, const Rect.fromLTWH(0, 0, 500, 300));
  });
}
