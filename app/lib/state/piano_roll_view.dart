import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  }) => PianoRollView(
    tool: tool ?? this.tool,
    snap: snap ?? this.snap,
    pxPerBeat: pxPerBeat ?? this.pxPerBeat,
    keyHeight: keyHeight,
    scrollX: scrollX ?? this.scrollX,
    scrollY: scrollY ?? this.scrollY,
    selection: selection ?? this.selection,
    lastLength: lastLength ?? this.lastLength,
  );
}

class PianoRollViewNotifier extends Notifier<PianoRollView> {
  @override
  PianoRollView build() => const PianoRollView();

  void setTool(PianoTool t) => state = state.copyWith(tool: t);
  void setSnap(Snap s) => state = state.copyWith(snap: s);
  void setLastLength(int t) => state = state.copyWith(lastLength: math.max(1, t));
  void select(Set<int> ids) => state = state.copyWith(selection: {...ids});
  void clearSelection() => state = state.copyWith(selection: const {});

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
