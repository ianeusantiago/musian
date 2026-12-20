import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/music_theory.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';

/// Muted notes are drawn at 40% opacity.
double noteOpacity(NoteModel n) => n.muted ? .4 : 1;

/// Accent tinted by velocity (lighter = softer, like FL), muted at 40%.
Color noteFill(Color accent, NoteModel n) {
  final soft = Color.lerp(accent, const Color(0xFFFFFFFF), .6)!;
  final c = Color.lerp(soft, accent, n.velocity.clamp(0.0, 1.0))!;
  return c.withValues(alpha: noteOpacity(n));
}

/// Color group tint (plan 20): group 0 is the accent, the other 15 rotate its
/// hue in 22.5° steps (same lightness/saturation, so they read in both themes).
Color noteGroupColor(MusianPalette p, int group) {
  final g = group.clamp(0, kNoteColors - 1);
  if (g == 0) return p.accent;
  final h = HSLColor.fromColor(p.accent);
  return h.withHue((h.hue + g * 360 / kNoteColors) % 360).toColor();
}

/// Note body color: velocity-tinted color group.
Color noteColor(MusianPalette p, NoteModel n) => noteFill(noteGroupColor(p, n.color), n);

enum NoteMarker { none, slide, porta }

/// Slide notes get a triangle (slide wins over porta, as in the engine), porta an arrow.
NoteMarker noteMarker(NoteModel n) => n.slide ? NoteMarker.slide : (n.porta ? NoteMarker.porta : NoteMarker.none);

enum _Mode { none, move, resize, paint, erase, band }

/// The note area: grid, notes and the tool gestures. Each gesture is
/// applied live and recorded as one undo step on pointer up.
class NoteGrid extends ConsumerStatefulWidget {
  const NoteGrid({
    super.key,
    required this.channelId,
    required this.notes,
    required this.patternTicks,
    required this.onPreview,
  });
  final int channelId;
  final List<NoteModel> notes;
  final int patternTicks;
  final void Function(int pitch) onPreview;

  @override
  ConsumerState<NoteGrid> createState() => _NoteGridState();
}

class _NoteGridState extends ConsumerState<NoteGrid> {
  _Mode _mode = _Mode.none;
  List<NoteModel>? _before;
  List<NoteModel> _live = const [];
  bool _changed = false;

  int? _noteId;
  int _downTick = 0;
  int _origStart = 0;
  int _paintStart = 0;
  int _paintPitch = 0;
  Offset? _bandFrom, _bandTo;
  (int, Duration)? _lastTap;

  PianoRollView get _v => ref.read(pianoRollViewProvider);
  PianoRollViewNotifier get _vn => ref.read(pianoRollViewProvider.notifier);
  ChannelRack get _rack => ref.read(channelRackProvider.notifier);

  NoteModel? _hit(Offset pos) {
    final v = _v;
    final tick = v.xToTick(pos.dx);
    final pitch = v.yToPitch(pos.dy);
    for (final n in _live.reversed) {
      if (n.pitch == pitch && tick >= n.start && tick < n.end) return n;
    }
    return null;
  }

  bool _onRightEdge(NoteModel n, Offset pos) {
    final v = _v;
    final endX = v.tickToX(n.end);
    return v.tickToX(n.end) - v.tickToX(n.start) > 8 && pos.dx >= endX - 6;
  }

  void _set(List<NoteModel> next) {
    _live = next;
    _changed = true;
    _rack.applyNotes(widget.channelId, next);
  }

  void _replace(NoteModel n) => _set([for (final x in _live) x.id == n.id ? n : x]);

  void _begin() {
    _before = widget.notes;
    _live = widget.notes;
    _changed = false;
  }

  void _down(PointerDownEvent e) {
    if (_mode != _Mode.none) return;
    _begin();
    final pos = e.localPosition;
    final v = _v;
    final hit = _hit(pos);
    final secondary = e.buttons & kSecondaryMouseButton != 0;
    _downTick = v.xToTick(pos.dx);
    // Double-click on a note (draw/paint/select): its properties panel.
    final dblTool = v.tool == PianoTool.draw || v.tool == PianoTool.paint || v.tool == PianoTool.select;
    if (!secondary && hit != null && dblTool) {
      final last = _lastTap;
      if (last != null && last.$1 == hit.id && e.timeStamp - last.$2 <= kDoubleTapTimeout) {
        _lastTap = null;
        _before = null;
        _vn.openProps(hit.id);
        return;
      }
      _lastTap = (hit.id, e.timeStamp);
    } else {
      _lastTap = null;
    }
    if (secondary || v.tool == PianoTool.delete) {
      _mode = _Mode.erase;
      if (hit != null) _set([for (final x in _live) if (x.id != hit.id) x]);
      return;
    }
    // Ctrl+drag on empty space: box select with any tool (FL).
    if (hit == null && v.tool != PianoTool.select && HardwareKeyboard.instance.isControlPressed) {
      _mode = _Mode.band;
      _bandFrom = _bandTo = pos;
      setState(() {});
      return;
    }
    switch (v.tool) {
      case PianoTool.draw:
      case PianoTool.paint:
        if (hit != null) {
          _vn.setLastLength(hit.length);
          _grab(hit, resize: _onRightEdge(hit, pos));
          widget.onPreview(hit.pitch);
          return;
        }
        final start = math.max(0, snapTick(_downTick, v.snap, floor: true));
        final pitch = v.snapPitch(v.yToPitch(pos.dy));
        final chord = v.chord;
        if (chord != null) {
          // Chord stamp: the whole chord at once, one undo step on release.
          _set([
            ..._live,
            for (final cp in chordPitches(pitch, chord, v.inversion))
              v.newNote(start, v.lastLength, cp),
          ]);
          widget.onPreview(pitch);
          return;
        }
        final n = v.newNote(start, v.lastLength, pitch);
        _set([..._live, n]);
        widget.onPreview(pitch);
        if (v.tool == PianoTool.paint) {
          _mode = _Mode.paint;
          _paintStart = start;
          _paintPitch = pitch;
        } else {
          _grab(n, resize: false);
        }
      case PianoTool.mute:
        if (hit != null) _replace(hit.copyWith(muted: !hit.muted));
      case PianoTool.slice:
        if (hit != null) {
          final cut = sliceNote(_live, hit.id, snapTick(_downTick, v.snap));
          if (cut != null) _set(cut);
        }
      case PianoTool.select:
        if (hit != null) {
          final ctrl = HardwareKeyboard.instance.isControlPressed;
          final sel = v.selection;
          _vn.select(ctrl
              ? (sel.contains(hit.id) ? ({...sel}..remove(hit.id)) : {...sel, hit.id})
              : {hit.id});
        } else {
          _mode = _Mode.band;
          _bandFrom = _bandTo = pos;
          setState(() {});
        }
      case PianoTool.delete:
        break;
    }
  }

  void _grab(NoteModel n, {required bool resize}) {
    _mode = resize ? _Mode.resize : _Mode.move;
    _noteId = n.id;
    _origStart = n.start;
  }

  NoteModel? _note(int? id) {
    for (final n in _live) {
      if (n.id == id) return n;
    }
    return null;
  }

  void _move(PointerMoveEvent e) {
    final pos = e.localPosition;
    final v = _v;
    final tick = v.xToTick(pos.dx);
    switch (_mode) {
      case _Mode.move:
        final n = _note(_noteId);
        if (n == null) return;
        final start = math.max(0, _origStart + snapTick(tick - _downTick, v.snap));
        final pitch = v.snapPitch(v.yToPitch(pos.dy));
        if (start == n.start && pitch == n.pitch) return;
        if (pitch != n.pitch) widget.onPreview(pitch);
        _replace(n.copyWith(start: start, pitch: pitch));
      case _Mode.resize:
        final n = _note(_noteId);
        if (n == null) return;
        final g = snapBypassed ? 1 : math.max(1, v.snap.ticks);
        final len = math.max(g, snapTick(tick, v.snap) - n.start);
        if (len == n.length) return;
        _replace(n.copyWith(length: len));
        _vn.setLastLength(len);
      case _Mode.paint:
        final len = math.max(1, v.lastLength);
        final k = ((tick - _paintStart) / len).floor();
        if (k < 0) return;
        final s = _paintStart + k * len;
        final taken = _live.any((n) => n.pitch == _paintPitch && n.start < s + len && n.end > s);
        if (!taken) {
          _set([..._live, v.newNote(s, len, _paintPitch)]);
        }
      case _Mode.erase:
        final hit = _hit(pos);
        if (hit != null) _set([for (final x in _live) if (x.id != hit.id) x]);
      case _Mode.band:
        setState(() => _bandTo = pos);
      case _Mode.none:
        break;
    }
  }

  void _up(PointerEvent e) {
    if (_mode == _Mode.band && _bandFrom != null && _bandTo != null) {
      final v = _v;
      final r = Rect.fromPoints(_bandFrom!, _bandTo!);
      _vn.select({
        for (final n in _live)
          if (Rect.fromLTRB(v.tickToX(n.start), v.pitchToY(n.pitch), v.tickToX(n.end),
                  v.pitchToY(n.pitch) + v.keyHeight)
              .overlaps(r))
            n.id,
      });
      _bandFrom = _bandTo = null;
      setState(() {});
    }
    final before = _before;
    if (_changed) _lastTap = null; // a drag is not the first click of a double-click
    if (before != null && _changed) {
      _rack.commitNotes(widget.channelId, before, _live);
      final ids = {for (final n in _live) n.id};
      final sel = _v.selection.where(ids.contains).toSet();
      if (sel.length != _v.selection.length) _vn.select(sel);
    }
    _mode = _Mode.none;
    _before = null;
    _changed = false;
    _noteId = null;
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed) {
      _vn.zoomAt(e.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15, e.localPosition.dx);
    } else if (kb.isShiftPressed) {
      _vn.scrollBy(e.scrollDelta.dy, 0);
    } else {
      // Plain wheel scrolls by whole keys.
      final keys = (e.scrollDelta.dy / 40).round().clamp(-6, 6);
      _vn.scrollBy(e.scrollDelta.dx, (keys == 0 ? e.scrollDelta.dy.sign : keys) * _v.keyHeight * 3);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    final cursor = switch (v.tool) {
      PianoTool.select => SystemMouseCursors.basic,
      PianoTool.slice => SystemMouseCursors.precise,
      _ => SystemMouseCursors.click,
    };
    return MouseRegion(
      cursor: cursor,
      child: Listener(
        key: const Key('prGrid'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _up,
        onPointerSignal: _signal,
        onPointerPanZoomUpdate: (e) => _vn.scrollBy(-e.panDelta.dx, -e.panDelta.dy),
        child: ClipRect(
          child: CustomPaint(
            size: Size.infinite,
            painter: _GridPainter(
              v,
              p,
              widget.notes,
              widget.patternTicks,
              _bandFrom == null || _bandTo == null ? null : Rect.fromPoints(_bandFrom!, _bandTo!),
            ),
          ),
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.v, this.p, this.notes, this.patternTicks, this.band);
  final PianoRollView v;
  final MusianPalette p;
  final List<NoteModel> notes;
  final int patternTicks;
  final Rect? band;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = p.content);
    final dark = Paint()..color = p.contentAlt;
    final shade = Paint()..color = p.base.withValues(alpha: .28);
    final line = Paint()..color = p.gridLine;
    final top = v.yToPitch(0);
    final bottom = v.yToPitch(size.height);
    for (var pitch = top; pitch >= bottom; pitch--) {
      final y = v.pitchToY(pitch);
      if (isBlackKey(pitch)) canvas.drawRect(Rect.fromLTWH(0, y, size.width, v.keyHeight), dark);
      if (rowOutOfScale(v, pitch)) canvas.drawRect(Rect.fromLTWH(0, y, size.width, v.keyHeight), shade);
      if (pitch % 12 == 0) {
        canvas.drawLine(Offset(0, y + v.keyHeight), Offset(size.width, y + v.keyHeight), line);
      }
    }
    // Vertical lines: steps faint, beats normal, bars strong.
    final stepPx = v.pxPerBeat / 4;
    final first = (v.scrollX / stepPx).floor();
    for (var s = first; ; s++) {
      final x = s * stepPx - v.scrollX;
      if (x > size.width) break;
      final a = s % 16 == 0 ? 1.0 : (s % 4 == 0 ? .6 : .25);
      if (stepPx < 6 && s % 4 != 0) continue;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height),
          Paint()..color = p.gridLine.withValues(alpha: p.gridLine.a * a));
    }
    // Beyond the pattern: dimmed (kept, not played).
    final endX = v.tickToX(patternTicks);
    if (endX < size.width) {
      canvas.drawRect(Rect.fromLTRB(math.max(0, endX), 0, size.width, size.height),
          Paint()..color = p.base.withValues(alpha: .45));
    }
    final sel = v.selection;
    for (final n in notes) {
      final r = Rect.fromLTRB(v.tickToX(n.start), v.pitchToY(n.pitch) + 1, v.tickToX(n.end),
          v.pitchToY(n.pitch) + v.keyHeight - 1);
      if (r.right < 0 || r.left > size.width || r.bottom < 0 || r.top > size.height) continue;
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(2));
      final group = noteGroupColor(p, n.color);
      canvas.drawRRect(rr, Paint()..color = noteFill(group, n));
      canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = sel.contains(n.id) ? 1.5 : 1
          ..color = (sel.contains(n.id) ? p.text : group).withValues(alpha: noteOpacity(n)),
      );
      _marker(canvas, r, n);
    }
    final b = band;
    if (b != null) {
      canvas.drawRect(b, Paint()..color = p.accent.withValues(alpha: .12));
      canvas.drawRect(
          b,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = p.accent);
    }
  }

  void _marker(Canvas canvas, Rect r, NoteModel n) {
    final m = noteMarker(n);
    if (m == NoteMarker.none) return;
    final s = math.min(r.height - 2, math.max(0.0, r.width - 2)).clamp(0.0, 8.0);
    if (s < 3) return;
    final paint = Paint()..color = p.text.withValues(alpha: .85 * noteOpacity(n));
    final cy = r.center.dy;
    final path = Path();
    if (m == NoteMarker.slide) {
      // Triangle pointing right at the note start.
      final x = r.left + 2;
      path
        ..moveTo(x, cy - s / 2)
        ..lineTo(x + s, cy)
        ..lineTo(x, cy + s / 2)
        ..close();
      canvas.drawPath(path, paint);
    } else {
      // Small arrow (glide in) at the note start.
      final x = r.left + 2;
      canvas.drawLine(Offset(x, cy), Offset(x + s, cy), paint..strokeWidth = 1.2);
      path
        ..moveTo(x + s - 3, cy - 3)
        ..lineTo(x + s, cy)
        ..lineTo(x + s - 3, cy + 3);
      canvas.drawPath(path, paint..style = PaintingStyle.stroke);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.v != v || old.p != p || old.notes != notes || old.band != band ||
      old.patternTicks != patternTicks;
}
