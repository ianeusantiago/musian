import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_groups.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/notes.dart';
import '../../state/step_props.dart';
import '../../theme/musian_theme.dart';
import 'channel_row.dart' show kStepStripLeft;
import 'step_button.dart';

const double kGraphHeight = 84;

/// Panel margin + border + padding: bars start at [kStepStripLeft] like the pads.
const double kGraphInset = 6 + 1 + 4;

/// Graph Editor panel state (Ctrl+K / channel menu): open + current lane.
class GraphEditorState {
  const GraphEditorState({this.open = false, this.lane = StepLane.velocity});
  final bool open;
  final StepLane lane;
}

class GraphEditorCtl extends Notifier<GraphEditorState> {
  @override
  GraphEditorState build() => const GraphEditorState();

  void toggle() => state = GraphEditorState(open: !state.open, lane: state.lane);
  void open() => state = GraphEditorState(open: true, lane: state.lane);
  void lane(StepLane l) => state = GraphEditorState(open: state.open, lane: l);
}

final graphEditorProvider = NotifierProvider<GraphEditorCtl, GraphEditorState>(GraphEditorCtl.new);

/// FL Graph Editor (§7.1) for the selected channel: one property lane at a
/// time, one bar per step. Drag: set bars; right-drag: ramp; Alt+click:
/// default. Each gesture is one undo step. The Note lane is free (it does
/// not snap to the Piano Roll scale: plan 21 decision).
class GraphEditor extends ConsumerStatefulWidget {
  const GraphEditor({super.key});

  @override
  ConsumerState<GraphEditor> createState() => _GraphEditorState();
}

class _GraphEditorState extends ConsumerState<GraphEditor> {
  Map<int, StepProps>? _before;
  int? _last;
  double? _lastV;
  (int, double)? _rampFrom;
  bool _ramp = false;

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);

  (int, double) _at(Offset p, int n) {
    final i = stepNearest(p.dx, n);
    final v = (1 - p.dy / kGraphHeight).clamp(0.0, 1.0);
    return (i, v);
  }

  void _down(PointerDownEvent e, ChannelModel c, StepLane lane) {
    final n = c.steps.length;
    if (n == 0) return;
    final (i, v) = _at(e.localPosition, n);
    _before = Map.of(c.props);
    if (HardwareKeyboard.instance.isAltPressed && e.buttons == kPrimaryButton) {
      _rack.applyStepProps(c.id, {...c.props, i: stepLaneReset(lane, c.propsAt(i))});
      _finish(c.id, 'Graph Editor');
      return;
    }
    _ramp = e.buttons == kSecondaryButton;
    if (_ramp) {
      _rampFrom = (i, v);
    } else {
      _last = i;
      _lastV = v;
      _set(c, lane, {i: v});
    }
  }

  void _set(ChannelModel c, StepLane lane, Map<int, double> values) {
    final base = _ramp ? _before! : c.props;
    final next = {...base};
    for (final e in values.entries) {
      next[e.key] = stepLaneSet(lane, base[e.key] ?? kStepDefaults, e.value);
    }
    _rack.applyStepProps(c.id, next);
  }

  void _move(PointerMoveEvent e, StepLane lane) {
    final c = ref.read(selectedChannelModelProvider);
    if (c == null || _before == null || c.steps.isEmpty) return;
    final (i, v) = _at(e.localPosition, c.steps.length);
    if (_ramp) {
      final (i0, v0) = _rampFrom!;
      final lo = i0 < i ? i0 : i, hi = i0 < i ? i : i0;
      _set(c, lane, {
        for (var k = lo; k <= hi; k++) k: i == i0 ? v : v0 + (v - v0) * (k - i0) / (i - i0),
      });
      return;
    }
    // Paint: fill the steps skipped since the last event.
    final l = _last ?? i, lv = _lastV ?? v;
    final lo = l < i ? l : i, hi = l < i ? i : l;
    _set(c, lane, {
      for (var k = lo; k <= hi; k++) k: i == l ? v : lv + (v - lv) * (k - l) / (i - l),
    });
    _last = i;
    _lastV = v;
  }

  void _up(int id) => _finish(id, 'Graph Editor');

  void _finish(int id, String label) {
    final b = _before;
    _before = null;
    _last = null;
    _lastV = null;
    _rampFrom = null;
    _ramp = false;
    if (b != null) _rack.commitStepProps(id, b, label: label);
  }

  String _readout(StepLane lane, StepProps s) => switch (lane) {
        StepLane.note => noteName(s.pitch),
        StepLane.rep => s.rep <= 1 ? '1' : '${s.rep}',
        StepLane.fine => '${(s.fine * 100).round()} ct',
        StepLane.velocity => '${(s.velocity * 100).round()}%',
        StepLane.release => '${(s.release * 100).round()}%',
        StepLane.shift => '${(s.shift * 100).round()}%',
        StepLane.modX => '${(s.modX * 100).round()}',
        StepLane.modY => '${(s.modY * 100).round()}',
        StepLane.pan => '${(s.pan * 100).round()}',
      };

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final st = ref.watch(graphEditorProvider);
    final filter = ref.watch(rackGroupFilterProvider);
    final sel = ref.watch(selectedChannelModelProvider);
    // A channel hidden by the group filter is not edited.
    final c = sel != null && (filter == null || sel.group == filter) ? sel : null;
    final hint = ref.read(hintProvider.notifier);
    return Container(
      key: const Key('graphEditor'),
      margin: const EdgeInsets.fromLTRB(6, 4, 6, 4),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.contentAlt,
        border: Border.all(color: p.gridLine),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 2, children: [
            Text('Graph Editor${c == null ? '' : ' — ${c.name}'}',
                style: TextStyle(fontSize: 10, color: p.textMuted)),
            const SizedBox(width: 8),
            for (final l in StepLane.values)
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: GestureDetector(
                  key: Key('geLane-${stepLaneLabel(l)}'),
                  onTap: () => ref.read(graphEditorProvider.notifier).lane(l),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: l == st.lane ? p.accent.withValues(alpha: .25) : null,
                      border: Border.all(color: l == st.lane ? p.accent : p.gridLine),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Text(stepLaneLabel(l), style: TextStyle(fontSize: 10, color: p.text)),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 4),
          if (c == null || c.steps.isEmpty)
            SizedBox(
              height: kGraphHeight,
              child: Center(
                  child: Text('Selecione um canal', style: TextStyle(fontSize: 11, color: p.textMuted))),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: kStepStripLeft - kGraphInset),
              child: MouseRegion(
              onEnter: (_) => hint.show(st.lane == StepLane.note
                  ? 'Arraste: nota do passo (livre, sem escala)  |  Botão direito: rampa  |  Alt+clique: padrão'
                  : 'Arraste: definir  |  Botão direito: rampa  |  Alt+clique: padrão'),
              onExit: (_) => hint.clear(),
              child: Listener(
                key: const Key('geBars'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) => _down(e, c, st.lane),
                onPointerMove: (e) => _move(e, st.lane),
                onPointerUp: (_) => _up(c.id),
                onPointerCancel: (_) => _up(c.id),
                child: SizedBox(
                  width: stepStripWidth(c.steps.length),
                  height: kGraphHeight,
                  child: CustomPaint(
                    painter: _BarsPainter(
                        [for (var i = 0; i < c.steps.length; i++) stepLaneNorm(st.lane, c.propsAt(i))],
                        c.steps,
                        st.lane,
                        p),
                  ),
                ),
              ),
            ),
            ),
          if (c != null && c.steps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: kStepStripLeft - kGraphInset),
              child: SizedBox(
              width: stepStripWidth(c.steps.length),
              height: 10,
              child: Stack(children: [
              for (var i = 0; i < c.steps.length; i++)
                Positioned(
                  left: stepLeft(i),
                  top: 0,
                  width: kStepWidth,
                  child: Text(
                    _readout(st.lane, c.propsAt(i)),
                    key: Key('geValue$i'),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    textAlign: TextAlign.center,
                    style: musianMono.copyWith(fontSize: 7, color: p.textMuted),
                  ),
                ),
            ]),
            ),
            ),
        ],
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.values, this.on, this.lane, this.p);
  final List<double> values;
  final List<bool> on;
  final StepLane lane;
  final MusianPalette p;

  bool get _bipolar => const {StepLane.fine, StepLane.modX, StepLane.modY, StepLane.pan}.contains(lane);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = p.content);
    final mid = size.height / 2;
    if (_bipolar) {
      canvas.drawLine(Offset(0, mid), Offset(size.width, mid), Paint()..color = p.gridLine);
    }
    for (var i = 0; i < values.length; i++) {
      final x = stepLeft(i) - 2;
      final y = size.height * (1 - values[i]);
      final top = _bipolar ? (y < mid ? y : mid) : y;
      final bottom = _bipolar ? (y < mid ? mid : y) : size.height;
      canvas.drawRect(
        Rect.fromLTRB(x + 2, top, x + 2 + kStepWidth, bottom < top + 1 ? top + 1 : bottom),
        Paint()..color = p.accent.withValues(alpha: on[i] ? 1 : .35),
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.lane != lane || old.p != p || !_eq(old.values, values) || !_eq2(old.on, on);

  static bool _eq(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _eq2(List<bool> a, List<bool> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
