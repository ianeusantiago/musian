import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/hint.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart';
import 'curve_painter.dart';

/// Title of the automation editor window.
String automationWindowTitle(WidgetRef ref) {
  final id = ref.watch(windowManagerProvider
      .select((ws) => ws.where((w) => w.kind == WindowKind.automation).firstOrNull?.channel));
  final a = id == null ? null : ref.watch(automationsProvider.notifier).byId(id);
  ref.watch(automationsProvider);
  return a == null ? 'Automação' : 'Automação — ${a.name}';
}

/// Point editor of the automation the window shows (FL's automation clip
/// editor): right-click empty adds a point; drag a point moves it (snap
/// unless Alt); drag the round handle between points sets the tension
/// (double-click: 0); right-click a point: curve type, type a value, delete.
class AutomationWindowBody extends ConsumerStatefulWidget {
  const AutomationWindowBody({super.key});

  @override
  ConsumerState<AutomationWindowBody> createState() => _AutomationWindowBodyState();
}

/// [v] (0..1) as the target of [a] reads it: BPM for the tempo, else percent.
String automationValueText(AutomationModel a, double v) {
  if (a.target.kind != kAutoTempo) return '${_num(v * 100)}%';
  return '${_num(tempoOf(v))} BPM';
}

String _num(double v) => v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

const double _pad = 10;
const double _hitPx = 7;

enum _DragKind { point, tension }

class _AutomationWindowBodyState extends ConsumerState<AutomationWindowBody> {
  final _menu = MenuController();
  int? _menuPoint;
  List<AutoPoint>? _preview; // while dragging
  _DragKind? _drag;
  int _dragIndex = 0;
  double _tensionFrom = 0, _dragDy = 0;
  int? _hover; // point under the mouse
  int? _typing; // point whose value is being typed
  final _typed = TextEditingController();
  final _typedFocus = FocusNode(debugLabel: 'automation-value');

  Automations get _autos => ref.read(automationsProvider.notifier);

  @override
  void dispose() {
    _typed.dispose();
    _typedFocus.dispose();
    super.dispose();
  }

  int get _snap => ref.read(playlistViewProvider).snap.ticks;
  bool get _alt => HardwareKeyboard.instance.isAltPressed;

  Offset _pos(AutoPoint p, int length, Size s) => Offset(
      _pad + p.t / length * (s.width - 2 * _pad), _pad + (1 - p.v) * (s.height - 2 * _pad));

  double _tick(double x, int length, Size s) =>
      ((x - _pad) / (s.width - 2 * _pad) * length).clamp(0.0, length.toDouble());

  double _value(double y, Size s) => (1 - (y - _pad) / (s.height - 2 * _pad)).clamp(0.0, 1.0);

  /// Handle of segment i (between points i and i+1): middle of the curve.
  Offset _handle(List<AutoPoint> ps, int i, int length, Size s) {
    final a = ps[i], b = ps[i + 1];
    final t = (a.t + b.t) / 2;
    return _pos(AutoPoint(t, evalPoints(ps, t)), length, s);
  }

  int? _hitPoint(List<AutoPoint> ps, Offset at, int length, Size s) {
    for (var i = ps.length - 1; i >= 0; i--) {
      if ((_pos(ps[i], length, s) - at).distance <= _hitPx) return i;
    }
    return null;
  }

  int? _hitHandle(List<AutoPoint> ps, Offset at, int length, Size s) {
    for (var i = 0; i < ps.length - 1; i++) {
      if (ps[i].t == ps[i + 1].t || ps[i].type == CurveType.hold) continue;
      if ((_handle(ps, i, length, s) - at).distance <= _hitPx) return i;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final id = ref.watch(windowManagerProvider
        .select((ws) => ws.where((w) => w.kind == WindowKind.automation).firstOrNull?.channel));
    final list = ref.watch(automationsProvider);
    final a = id == null ? null : list.where((x) => x.id == id).firstOrNull;
    if (a == null) {
      return Center(child: Text('Nenhum clipe de automação', style: TextStyle(color: p.textMuted)));
    }
    final ps = _preview ?? a.points;
    ref.watch(projectProvider.select((s) => s.tracks)); // clip resizes change the range
    final len = _autos.rangeOf(a.id);
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      return MenuAnchor(
        controller: _menu,
        menuChildren: _menuPoint == null ? const [] : _pointMenu(a, _menuPoint!),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapUp: (d) {
            final i = _hitPoint(ps, d.localPosition, len, size);
            if (i != null) {
              setState(() => _menuPoint = i);
              _menu.open(position: d.localPosition);
              return;
            }
            _autos.setPoints(
                a.id,
                addPoint(a.points, _tick(d.localPosition.dx, len, size), _value(d.localPosition.dy, size),
                    length: len, snapTicks: _snap, bypass: _alt),
                label: 'Add automation point');
          },
          onDoubleTapDown: (d) {
            final h = _hitHandle(a.points, d.localPosition, len, size);
            if (h != null && a.points[h].tension != 0) {
              _autos.setPoints(a.id, setTension(a.points, h, 0), label: 'Reset tension');
            }
          },
          onDoubleTap: () {},
          onPanStart: (d) {
            final i = _hitPoint(a.points, d.localPosition, len, size);
            if (i != null) {
              _drag = _DragKind.point;
              _dragIndex = i;
              return;
            }
            final h = _hitHandle(a.points, d.localPosition, len, size);
            if (h != null) {
              _drag = _DragKind.tension;
              _dragIndex = h;
              _tensionFrom = a.points[h].tension;
              _dragDy = 0;
            }
          },
          onPanUpdate: (d) {
            switch (_drag) {
              case _DragKind.point:
                setState(() => _preview = movePoint(a.points, _dragIndex,
                    _tick(d.localPosition.dx, len, size), _value(d.localPosition.dy, size),
                    length: len, snapTicks: _snap, bypass: _alt));
              case _DragKind.tension:
                _dragDy += d.delta.dy;
                // Dragging up bends towards a fast start (FL feel): 150 px = full.
                final up = a.points[_dragIndex + 1].v >= a.points[_dragIndex].v;
                final k = (up ? 1 : -1) * _dragDy / 150;
                setState(() => _preview = setTension(a.points, _dragIndex, _tensionFrom + k));
              case null:
                break;
            }
          },
          onPanEnd: (_) {
            final next = _preview;
            final kind = _drag;
            setState(() {
              _preview = null;
              _drag = null;
            });
            if (next != null) {
              _autos.setPoints(a.id, next,
                  label: kind == _DragKind.tension ? 'Automation tension' : 'Move automation point');
            }
          },
          onPanCancel: () => setState(() {
            _preview = null;
            _drag = null;
          }),
          child: MouseRegion(
            onHover: (e) {
              final i = _hitPoint(ps, e.localPosition, len, size);
              if (i != _hover) setState(() => _hover = i);
            },
            onEnter: (_) => ref.read(hintProvider.notifier).show(
                'Clique direito: ponto  |  Arraste: mover (Alt: sem grade)  |  Bolinha: tensão'),
            onExit: (_) {
              ref.read(hintProvider.notifier).clear();
              if (_hover != null) setState(() => _hover = null);
            },
            child: Stack(children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _GridPainter(len, p.gridLine),
                  foregroundPainter: _EditorPainter(ps, len, p.accent, p.text),
                ),
              ),
              if (a.target.kind == kAutoTempo)
                for (final v in _gridValues)
                  Positioned(
                    left: _pad + 8,
                    top: (_pad + (1 - v) * (size.height - 2 * _pad) - (v == 0 ? 13 : 0)).toDouble(),
                    child: IgnorePointer(
                      child: Text(_num(tempoOf(v)),
                          style: musianMono.copyWith(fontSize: 9, color: p.textMuted)),
                    ),
                  ),
              if (_labelled(ps) case final i?) _valueLabel(a, ps[i], len, size, p),
              if (_typing != null && _typing! < ps.length) _typeField(a, ps, size, p),
            ]),
          ),
        ),
      );
    });
  }

  /// Point whose value is shown: the dragged one, else the one under the mouse.
  int? _labelled(List<AutoPoint> ps) {
    if (_typing != null || _drag == _DragKind.tension) return null;
    final i = _drag == _DragKind.point ? _dragIndex : _hover;
    return i != null && i < ps.length ? i : null;
  }

  Widget _valueLabel(AutomationModel a, AutoPoint pt, int len, Size size, MusianPalette p) {
    final at = _pos(pt, len, size);
    return Positioned(
      left: at.dx > size.width - 90 ? null : at.dx + 9,
      right: at.dx > size.width - 90 ? size.width - at.dx + 9 : null,
      top: (at.dy - 20).clamp(0, math.max(0, size.height - 18)).toDouble(),
      child: IgnorePointer(
        child: Container(
          key: const Key('autoValueLabel'),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          color: p.content,
          child: Text(automationValueText(a, pt.v), style: musianMono.copyWith(fontSize: 11, color: p.text)),
        ),
      ),
    );
  }

  Widget _typeField(AutomationModel a, List<AutoPoint> ps, Size size, MusianPalette p) {
    final len = _autos.rangeOf(a.id);
    final at = _pos(ps[_typing!], len, size);
    return Positioned(
      left: (at.dx + 8).clamp(0, math.max(0, size.width - 70)).toDouble(),
      top: (at.dy - 10).clamp(0, math.max(0, size.height - 22)).toDouble(),
      width: 64,
      height: 22,
      child: TextField(
        key: const Key('autoValueField'),
        controller: _typed,
        focusNode: _typedFocus,
        style: musianMono.copyWith(fontSize: 11, color: p.text),
        decoration: InputDecoration(
          isDense: true,
          suffixText: a.target.kind == kAutoTempo ? 'BPM' : '%',
          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          filled: true,
          fillColor: p.content,
          border: OutlineInputBorder(borderSide: BorderSide(color: p.accent)),
        ),
        onSubmitted: (s) {
          final i = _typing!;
          setState(() => _typing = null);
          final v = double.tryParse(s.replaceAll(',', '.').trim());
          if (v == null || !v.isFinite) return;
          _autos.setPoints(a.id, setValue(a.points, i, a.target.kind == kAutoTempo ? tempoNorm(v) : v / 100), label: 'Automation value');
        },
        onTapOutside: (_) => setState(() => _typing = null),
      ),
    );
  }

  List<Widget> _pointMenu(AutomationModel a, int i) {
    if (i >= a.points.length) return const [];
    final cur = a.points[i].type;
    return [
      for (final t in CurveType.values)
        MenuItemButton(
          onPressed: () => _autos.setPoints(a.id, setType(a.points, i, t), label: 'Curve type'),
          child: Text(t == cur ? '• ${t.label}' : t.label),
        ),
      MenuItemButton(
        onPressed: () => setState(() {
          _typing = i;
          _typed.text = a.target.kind == kAutoTempo
              ? _num(tempoOf(a.points[i].v))
              : (a.points[i].v * 100).toStringAsFixed(1);
          // The menu gives the keyboard back to the shell: take it after that.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _typing != null) _typedFocus.requestFocus();
          });
        }),
        child: const Text('Digitar valor…'),
      ),
      MenuItemButton(
        onPressed: a.points.length <= 2
            ? null
            : () {
                final next = deletePoint(a.points, i);
                if (next != null) _autos.setPoints(a.id, next, label: 'Delete automation point');
              },
        child: const Text('Apagar'),
      ),
    ];
  }
}

const _gridValues = [0.0, .25, .5, .75, 1.0];

class _GridPainter extends CustomPainter {
  _GridPainter(this.length, this.color);
  final int length;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width - 2 * _pad;
    final line = Paint()..color = color;
    for (var t = 0; t <= length; t += 96) {
      final x = _pad + t / length * w;
      canvas.drawLine(Offset(x, _pad), Offset(x, size.height - _pad),
          line..strokeWidth = t % kBarTicks == 0 ? 1 : 0.5);
    }
    for (final v in _gridValues) {
      final y = _pad + (1 - v) * (size.height - 2 * _pad);
      canvas.drawLine(Offset(_pad, y), Offset(size.width - _pad, y), line..strokeWidth = .5);
    }
  }

  @override
  bool shouldRepaint(_GridPainter o) => o.length != length || o.color != color;
}

class _EditorPainter extends CustomPainter {
  _EditorPainter(this.points, this.length, this.color, this.ink);
  final List<AutoPoint> points;
  final int length;
  final Color color, ink;

  @override
  void paint(Canvas canvas, Size size) {
    final inner = Rect.fromLTRB(_pad, _pad, size.width - _pad, size.height - _pad);
    if (inner.width <= 0 || inner.height <= 0) return;
    canvas.save();
    canvas.translate(inner.left, inner.top);
    CurvePainter(points: points, from: 0, to: length.toDouble(), color: color).paint(canvas, inner.size);
    canvas.restore();
    Offset pos(double t, double v) =>
        Offset(inner.left + t / length * inner.width, inner.top + (1 - v) * inner.height);
    // Tension handles.
    for (var i = 0; i < points.length - 1; i++) {
      if (points[i].t == points[i + 1].t || points[i].type == CurveType.hold) continue;
      final t = (points[i].t + points[i + 1].t) / 2;
      final c = pos(t, evalPoints(points, t));
      canvas.drawCircle(c, 3.5, Paint()..color = color.withValues(alpha: .25));
      canvas.drawCircle(
          c,
          3.5,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
    for (final p in points) {
      final c = pos(p.t, p.v);
      canvas.drawCircle(c, 5, Paint()..color = color);
      canvas.drawCircle(
          c,
          5,
          Paint()
            ..color = ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(_EditorPainter o) =>
      !identical(o.points, points) || o.length != length || o.color != color || o.ink != ink;
}
