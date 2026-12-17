import 'package:material_ui/material_ui.dart';

import '../theme/musian_theme.dart';
import 'timeline_screen.dart';

/// Start screen: big geometric "N" and "Novo projeto".
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Nitrous.background,
        body: SafeArea(
          child: Row(children: [
            const Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 0.8,
                  child: Padding(
                    padding: EdgeInsets.all(40),
                    child: CustomPaint(painter: NitrousMark()),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Musian',
                      style: TextStyle(
                          fontSize: 34, fontWeight: FontWeight.w700, color: Nitrous.ink)),
                  const SizedBox(height: 6),
                  const Text('Laboratório de som',
                      style: TextStyle(fontSize: 15, color: Nitrous.inkMuted)),
                  const SizedBox(height: 28),
                  FilledButton.icon(
                    key: const Key('newProject'),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Novo projeto'),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const TimelineScreen())),
                  ),
                ],
              ),
            ),
          ]),
        ),
      );
}

/// Geometric "N": two stems and a diagonal, with a translucent purple echo.
class NitrousMark extends CustomPainter {
  const NitrousMark();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width * 0.22;
    Path n(Offset o) => Path()
      ..moveTo(o.dx, o.dy + size.height)
      ..lineTo(o.dx, o.dy)
      ..lineTo(o.dx + s, o.dy)
      ..lineTo(o.dx + size.width - s, o.dy + size.height * 0.62)
      ..lineTo(o.dx + size.width - s, o.dy)
      ..lineTo(o.dx + size.width, o.dy)
      ..lineTo(o.dx + size.width, o.dy + size.height)
      ..lineTo(o.dx + size.width - s, o.dy + size.height)
      ..lineTo(o.dx + s, o.dy + size.height * 0.38)
      ..lineTo(o.dx + s, o.dy + size.height)
      ..close();
    canvas.drawPath(n(Offset(size.width * 0.04, size.height * 0.03)),
        Paint()..color = Nitrous.live.withValues(alpha: 0.28));
    canvas.drawPath(n(Offset.zero), Paint()..color = Nitrous.ink);
  }

  @override
  bool shouldRepaint(NitrousMark oldDelegate) => false;
}
