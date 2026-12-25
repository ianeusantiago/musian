import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'music_theory.dart';
import 'notes.dart';
import 'playlist_view.dart';

export 'playlist_view.dart' show Snap, kTicksPerBeat, snapBypassed;

enum PianoTool { draw, paint, delete, mute, slice, select }

const double kPianoMinPxPerBeat = 24;
const double kPianoMaxPxPerBeat = 768;

/// Snaps [tick] to [snap] (Alt held = no snap). [floor] picks the cell the
/// tick is in (placing notes) instead of the nearest line (moving/cutting).
int snapTick(int tick, Snap snap, {bool floor = false}) {
  final g = snapBypassed ? 1 : snap.ticks;
  if (g <= 1) return tick;
  return (floor ? (tick / g).floor() : (tick / g).round()) * g;
}

class PianoRollView {
  const PianoRollView({
    this.tool = PianoTool.draw,
    this.snap = Snap.step,
    this.pxPerBeat = 96,
    this.keyHeight = 14,
    this.scrollX = 0,
    this.scrollY = (kMaxPitch - kRootPitch) * 14 - 120,
    this.selection = const {},
    this.lastLength = kStepTicks,
    this.scaleSnap = false,
    this.scaleRoot = 0,
    this.scale = Scale.major,
    this.chord,
    this.inversion = 0,
    this.ghosts = false,
    this.lane = NoteProp.velocity,
    this.slideTool = false,
    this.portaTool = false,
    this.propsNote,
  });

  final PianoTool tool;
  final Snap snap;
  final double pxPerBeat;
  final double keyHeight;

  /// Scroll offsets in px (x: time axis, y: from the top row = pitch 127).
  final double scrollX;
  final double scrollY;
  final Set<int> selection;

  /// Length of new notes (ticks): the last one drawn, resized or clicked.
  final int lastLength;

  /// Snap to scale: new/moved notes and ↑/↓ stay in [scale] on [scaleRoot]
  /// (pitch class 0 = C); out-of-scale rows are shaded. Session-only (the
  /// .musian file has no view section).
  final bool scaleSnap;
  final int scaleRoot;
  final Scale scale;

  /// Chord stamp: the draw/paint click places this chord (null = single note).
  final Chord? chord;
  final int inversion;

  /// Ghost notes (Alt+V): other channels / overlapping patterns, read-only.
  final bool ghosts;

  /// Property shown/edited in the bottom lane.
  final NoteProp lane;

  /// Slide (S) / Porta (O) toggles: newly drawn notes are slide/porta notes.
  final bool slideTool, portaTool;

  /// Note whose properties panel is open (double-click), or null.
  final int? propsNote;

  double tickToX(num tick) => tick / kTicksPerBeat * pxPerBeat - scrollX;
  int xToTick(double x) => ((x + scrollX) / pxPerBeat * kTicksPerBeat).floor();
  double pitchToY(int pitch) => (kMaxPitch - pitch) * keyHeight - scrollY;
  int yToPitch(double y) => (kMaxPitch - ((y + scrollY) / keyHeight).floor()).clamp(0, kMaxPitch);

  PianoRollView copyWith({
    PianoTool? tool,
    Snap? snap,
    double? pxPerBeat,
    double? scrollX,
    double? scrollY,
    Set<int>? selection,
    int? lastLength,
    bool? scaleSnap,
    int? scaleRoot,
    Scale? scale,
    Object? chord = _keep,
    int? inversion,
    bool? ghosts,
    NoteProp? lane,
    bool? slideTool,
    bool? portaTool,
    Object? propsNote = _keep,
  }) => PianoRollView(
    tool: tool ?? this.tool,
    snap: snap ?? this.snap,
    pxPerBeat: pxPerBeat ?? this.pxPerBeat,
    keyHeight: keyHeight,
    scrollX: scrollX ?? this.scrollX,
    scrollY: scrollY ?? this.scrollY,
    selection: selection ?? this.selection,
    lastLength: lastLength ?? this.lastLength,
    scaleSnap: scaleSnap ?? this.scaleSnap,
    scaleRoot: scaleRoot ?? this.scaleRoot,
    scale: scale ?? this.scale,
    chord: identical(chord, _keep) ? this.chord : chord as Chord?,
    inversion: inversion ?? this.inversion,
    ghosts: ghosts ?? this.ghosts,
    lane: lane ?? this.lane,
    slideTool: slideTool ?? this.slideTool,
    portaTool: portaTool ?? this.portaTool,
    propsNote: identical(propsNote, _keep) ? this.propsNote : propsNote as int?,
  );

  /// A new note drawn at [start]/[pitch] (Slide/Porta toggles applied).
  NoteModel newNote(int start, int length, int pitch) => NoteModel(
      id: newNoteId(), start: start, length: length, pitch: pitch, slide: slideTool, porta: portaTool);

  /// [pitch] snapped to the scale when snap to scale is on.
  int snapPitch(int pitch) => scaleSnap ? snapToScale(pitch, scaleRoot, scale) : pitch;
}

const Object _keep = Object();

/// True when [pitch]'s row is shaded: snap to scale on and not in the scale.
bool rowOutOfScale(PianoRollView v, int pitch) =>
    v.scaleSnap && !inScale(pitch, v.scaleRoot, v.scale);

/// ↑/↓ (±1, or the next in-scale pitch with snap on) and Ctrl+↑/↓ (±12,
/// then snapped) for the notes in [ids]; null when any would leave 0–127.
List<NoteModel>? transposeInView(PianoRollView v, List<NoteModel> notes, Set<int> ids, int dir,
    {required bool octave}) {
  final out = <NoteModel>[];
  for (final n in notes) {
    if (!ids.contains(n.id)) {
      out.add(n);
      continue;
    }
    int? p;
    if (octave) {
      p = n.pitch + 12 * dir;
      if (p < 0 || p > kMaxPitch) return null;
      p = v.snapPitch(p);
    } else {
      p = v.scaleSnap ? nextInScale(n.pitch, dir, v.scaleRoot, v.scale) : n.pitch + dir;
    }
    if (p == null || p < 0 || p > kMaxPitch) return null;
    out.add(n.copyWith(pitch: p));
  }
  return out;
}



class PianoRollViewNotifier extends Notifier<PianoRollView> {
  @override
  PianoRollView build() => const PianoRollView();

  void setTool(PianoTool t) => state = state.copyWith(tool: t);
  void setSnap(Snap s) => state = state.copyWith(snap: s);
  void setLastLength(int t) => state = state.copyWith(lastLength: math.max(1, t));
  void select(Set<int> ids) => state = state.copyWith(selection: {...ids});
  void clearSelection() => state = state.copyWith(selection: const {});
  void setScaleSnap(bool on) => state = state.copyWith(scaleSnap: on);
  void setScaleRoot(int root) => state = state.copyWith(scaleRoot: root % 12);
  void setScale(Scale s) => state = state.copyWith(scale: s);
  void setChord(Chord? c) => state = state.copyWith(chord: c);
  void setInversion(int i) => state = state.copyWith(inversion: i.clamp(0, 3));
  void toggleGhosts() => state = state.copyWith(ghosts: !state.ghosts);
  void setLane(NoteProp p) => state = state.copyWith(lane: p);
  void toggleSlideTool() => state = state.copyWith(slideTool: !state.slideTool);
  void togglePortaTool() => state = state.copyWith(portaTool: !state.portaTool);
  void openProps(int? noteId) => state = state.copyWith(propsNote: noteId);

  void scrollBy(double dx, double dy) {
    final maxY = (kMaxPitch + 1) * state.keyHeight - 40;
    state = state.copyWith(
      scrollX: math.max(0, state.scrollX + dx),
      scrollY: (state.scrollY + dy).clamp(0, maxY).toDouble(),
    );
  }

  /// Horizontal zoom keeping the tick under [anchorX] (grid-local) in place.
  void zoomAt(double factor, double anchorX) {
    final old = state.pxPerBeat;
    final next = (old * factor).clamp(kPianoMinPxPerBeat, kPianoMaxPxPerBeat).toDouble();
    final beat = (state.scrollX + anchorX) / old;
    state = state.copyWith(pxPerBeat: next, scrollX: math.max(0, beat * next - anchorX));
  }
}

final pianoRollViewProvider = NotifierProvider<PianoRollViewNotifier, PianoRollView>(
  PianoRollViewNotifier.new,
);

/// Piano Roll clipboard (session): Ctrl+C copies the selected notes; each
/// Ctrl+V pastes them right after the copied span (then after the previous
/// paste), with new ids, as one undo step.
class NoteClipboard extends Notifier<List<NoteModel>> {
  int _pastes = 0;

  @override
  List<NoteModel> build() => const [];

  /// [cut]: the first paste puts them back where they were.
  void copy(List<NoteModel> notes, {bool cut = false}) {
    state = List.unmodifiable(notes);
    _pastes = cut ? -1 : 0;
  }

  (List<NoteModel>, Set<int>) paste(List<NoteModel> into) {
    if (state.isEmpty) return (into, const {});
    final s0 = state.map((n) => n.start).reduce(math.min);
    final e0 = state.map((n) => n.end).reduce(math.max);
    final shift = (e0 - s0) * ++_pastes;
    final copies = [for (final n in state) n.copyWith(id: newNoteId(), start: n.start + shift)];
    return ([...into, ...copies], {for (final n in copies) n.id});
  }
}

final noteClipboardProvider =
    NotifierProvider<NoteClipboard, List<NoteModel>>(NoteClipboard.new);
