import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'markers.dart';

enum PlaylistTool { draw, paint, select, slice, delete, mute, slip }

/// Grid snap; [ticks] are 1/96-beat ticks (none = 1, unused by [snapFrame]).
enum Snap {
  none(1),
  step(24),
  beat(96),
  bar(384);

  const Snap(this.ticks);
  final int ticks;
}

const double kMinPxPerBeat = 8;
const double kMaxPxPerBeat = 256;
const int kTicksPerBeat = 96;

double _framesPerTickD(double bpm, int sr) => sr * 60 / bpm / kTicksPerBeat;

int framesPerTick(double bpm, int sampleRate) => _framesPerTickD(bpm, sampleRate).round();

/// [bars]: lines follow the time signature markers (beats = 1/den notes
/// counted from the bar start). [floor]: the line at or before.
int snapFrame(int frame, Snap snap, double bpm, int sr, {BarMap? bars, bool floor = false}) {
  if (snap == Snap.none) return frame;
  if (bars != null) {
    final fpt = _framesPerTickD(bpm, sr);
    final div = switch (snap) { Snap.bar => null, Snap.beat => 1, _ => 4 };
    final t = frame / fpt;
    return ((floor ? bars.floor(t, div: div) : bars.nearest(t, div: div)) * fpt).round();
  }
  final grid = _framesPerTickD(bpm, sr) * snap.ticks;
  return ((frame / grid).round() * grid).round();
}

double frameToPx(int frame, double pxPerBeat, double bpm, int sr) =>
    frame / (sr * 60 / bpm) * pxPerBeat;

int pxToFrame(double px, double pxPerBeat, double bpm, int sr) =>
    (px / pxPerBeat * (sr * 60 / bpm)).round();

/// Alt held disables snapping.
bool get snapBypassed => HardwareKeyboard.instance.isAltPressed;

class PlaylistView {
  const PlaylistView({
    this.tool = PlaylistTool.draw,
    this.snap = Snap.beat,
    this.pxPerBeat = 32,
    this.scrollPx = 0,
    this.selection = const {},
    this.trackSelection = const {},
  });

  final PlaylistTool tool;
  final Snap snap;
  final double pxPerBeat;

  /// Horizontal scroll offset of the time axis, in px.
  final double scrollPx;
  final Set<int> selection;

  /// Track ids selected on the headers (for grouping).
  final Set<int> trackSelection;

  PlaylistView copyWith({
    PlaylistTool? tool,
    Snap? snap,
    double? pxPerBeat,
    double? scrollPx,
    Set<int>? selection,
    Set<int>? trackSelection,
  }) => PlaylistView(
    tool: tool ?? this.tool,
    snap: snap ?? this.snap,
    pxPerBeat: pxPerBeat ?? this.pxPerBeat,
    scrollPx: scrollPx ?? this.scrollPx,
    selection: selection ?? this.selection,
    trackSelection: trackSelection ?? this.trackSelection,
  );
}

class PlaylistViewNotifier extends Notifier<PlaylistView> {
  @override
  PlaylistView build() => const PlaylistView();

  void setTool(PlaylistTool t) => state = state.copyWith(tool: t);
  void setSnap(Snap s) => state = state.copyWith(snap: s);
  void setScroll(double px) => state = state.copyWith(scrollPx: math.max(0, px));

  /// Zooms by [factor]; [anchorPx] is the mouse x relative to the time origin
  /// in the viewport. Adjusts [PlaylistView.scrollPx] so the beat under the
  /// mouse stays put.
  void zoomAt(double factor, double anchorPx) {
    final old = state.pxPerBeat;
    final next = (old * factor).clamp(kMinPxPerBeat, kMaxPxPerBeat).toDouble();
    final beat = (state.scrollPx + anchorPx) / old;
    state = state.copyWith(pxPerBeat: next, scrollPx: math.max(0, beat * next - anchorPx));
  }

  void select(Set<int> ids, {bool add = false}) =>
      state = state.copyWith(selection: add ? {...state.selection, ...ids} : {...ids});

  void clearSelection() => state = state.copyWith(selection: const {});

  int? _trackAnchor;

  void selectTracks(Set<int> ids) => state = state.copyWith(trackSelection: {...ids});

  void clearTracks() {
    _trackAnchor = null;
    selectTracks(const {});
  }

  /// A click on header [id]: alone, [toggle]d (Ctrl) or as the end of a
  /// [range] (Shift) over [rows], the visible track ids in order.
  void clickTrack(int id, List<int> rows, {bool toggle = false, bool range = false}) {
    final from = _trackAnchor == null ? -1 : rows.indexOf(_trackAnchor!), to = rows.indexOf(id);
    if (range && from >= 0 && to >= 0) {
      return selectTracks({...rows.sublist(math.min(from, to), math.max(from, to) + 1)});
    }
    _trackAnchor = id;
    final cur = state.trackSelection;
    selectTracks(!toggle
        ? {id}
        : cur.contains(id)
            ? cur.difference({id})
            : {...cur, id});
  }
}

final playlistViewProvider = NotifierProvider<PlaylistViewNotifier, PlaylistView>(
  PlaylistViewNotifier.new,
);
