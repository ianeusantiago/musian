import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/notes.dart';
import '../../state/patterns.dart';
import '../../state/piano_roll_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';

typedef GhostClip = ({int pattern, int start, int length, int offset});

/// Other patterns whose Playlist clips cover [playheadTick], with the tick
/// shift that maps their pattern-local ticks onto the current pattern's
/// (aligned to the current pattern's clip at the playhead; 0 without one).
List<({int pattern, int shift})> ghostOutlineSources({
  required int current,
  required int playheadTick,
  required List<GhostClip> clips,
}) {
  bool covers(GhostClip c) => c.start <= playheadTick && playheadTick < c.start + c.length;
  final here = clips.where(covers).toList();
  final cur = here.where((c) => c.pattern == current).firstOrNull;
  final base = cur == null ? null : cur.start - cur.offset;
  final out = <({int pattern, int shift})>[];
  for (final c in here) {
    if (c.pattern == current || out.any((o) => o.pattern == c.pattern)) continue;
    out.add((pattern: c.pattern, shift: base == null ? 0 : (c.start - c.offset) - base));
  }
  return out;
}

/// Ghost notes for the selected channel: [solid] = other channels of the
/// current pattern; [outline] = notes of overlapping Playlist patterns.
final ghostNotesProvider = Provider<({List<NoteModel> solid, List<NoteModel> outline})>((ref) {
  final ch = ref.watch(selectedChannelModelProvider);
  final pats = ref.watch(patternsProvider);
  if (ch == null) return (solid: const [], outline: const []);
  final cur = pats.currentPattern;
  final solid = [
    for (final e in cur.channels.entries)
      if (e.key != ch.id) ...e.value.notes,
  ];
  final proj = ref.watch(projectProvider);
  final tick = (proj.positionFrames * kTicksPerBeat * proj.bpm / 60 / proj.sampleRate).floor();
  final clips = <GhostClip>[
    for (final t in proj.tracks)
      for (final c in t.clips)
        if (c.isPattern && c.ticks != null)
          (pattern: c.pattern, start: c.ticks!.start, length: c.ticks!.length, offset: c.ticks!.offset),
  ];
  final outline = <NoteModel>[
    for (final s in ghostOutlineSources(current: cur.id, playheadTick: tick, clips: clips))
      if (pats.byId(s.pattern) case final p?)
        for (final d in p.channels.values)
          for (final n in d.notes) n.copyWith(start: n.start + s.shift),
  ];
  return (solid: solid, outline: outline);
});

/// Read-only faint overlay on the note grid: never hit-tested.
class GhostLayer extends ConsumerWidget {
  const GhostLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    final g = ref.watch(ghostNotesProvider);
    return IgnorePointer(
      child: ClipRect(
        child: CustomPaint(
          key: const Key('prGhostLayer'),
          size: Size.infinite,
          painter: _GhostPainter(v, p, g.solid, g.outline),
        ),
      ),
    );
  }
}

class _GhostPainter extends CustomPainter {
  _GhostPainter(this.v, this.p, this.solid, this.outline);
  final PianoRollView v;
  final MusianPalette p;
  final List<NoteModel> solid, outline;

  Rect _r(NoteModel n) => Rect.fromLTRB(v.tickToX(n.start), v.pitchToY(n.pitch) + 1,
      v.tickToX(n.end), v.pitchToY(n.pitch) + v.keyHeight - 1);

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = p.textMuted.withValues(alpha: .22);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..color = p.textMuted.withValues(alpha: .5);
    final view = Offset.zero & size;
    for (final n in solid) {
      final r = _r(n);
      if (r.overlaps(view)) canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(2)), fill);
    }
    for (final n in outline) {
      final r = _r(n);
      if (r.overlaps(view)) canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(2)), line);
    }
  }

  @override
  bool shouldRepaint(_GhostPainter old) =>
      old.v != v || old.p != p || old.solid != solid || old.outline != outline;
}
