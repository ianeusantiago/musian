import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/browser_drag.dart';
import '../../state/hint.dart';
import '../../state/markers.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import 'clip_view.dart' show kLaneLabelWidth;
import 'grid.dart';

/// Takes audio files dragged from the Browser over the lanes ([child], with
/// the track headers): a clip on the track under the mouse, snapped like the
/// Draw tool (Alt: free).
class PlaylistFileDrop extends ConsumerStatefulWidget {
  const PlaylistFileDrop({super.key, required this.laneOf, required this.child});

  /// Track of a visual row.
  final int Function(int row) laneOf;
  final Widget child;

  @override
  ConsumerState<PlaylistFileDrop> createState() => _PlaylistFileDropState();
}

class _PlaylistFileDropState extends ConsumerState<PlaylistFileDrop> {
  /// Row and frame under the drag.
  (int, int)? _at;

  (int, int) _place(Offset global) {
    final o = (context.findRenderObject()! as RenderBox).globalToLocal(global);
    final v = ref.read(playlistViewProvider);
    final s = ref.read(projectProvider);
    final f = math.max(0, pxToFrame(o.dx - kLaneLabelWidth, v.pxPerBeat, s.bpm, s.sampleRate));
    return (
      math.max(0, o.dy ~/ kLaneHeight),
      snapFrame(f, snapBypassed ? Snap.none : v.snap, s.bpm, s.sampleRate,
          bars: ref.read(markersProvider.notifier).bars, floor: true),
    );
  }

  Future<void> _drop(String path, Offset global) async {
    final (row, frame) = _place(global);
    setState(() => _at = null);
    final hint = ref.read(hintProvider.notifier);
    try {
      await ref.read(projectProvider.notifier).addFileAt(path, lane: widget.laneOf(row), frame: frame);
    } on MusianLoadException {
      hint.show('Não foi possível abrir este arquivo');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return DragTarget<BrowserDrag>(
      key: const Key('playlistDrop'),
      onWillAcceptWithDetails: (d) => d.data is SampleDrag,
      onMove: (d) {
        if (d.data is! SampleDrag) return;
        final at = _place(d.offset);
        if (at != _at) setState(() => _at = at);
      },
      onLeave: (_) => setState(() => _at = null),
      onAcceptWithDetails: (d) => unawaited(_drop((d.data as SampleDrag).path, d.offset)),
      builder: (context, _, _) {
        final v = ref.read(playlistViewProvider);
        final s = ref.read(projectProvider);
        return Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (_at case (final row, final frame))
              Positioned(
                left: kLaneLabelWidth + frameToPx(frame, v.pxPerBeat, s.bpm, s.sampleRate),
                top: row * kLaneHeight,
                height: kLaneHeight,
                width: 64,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: .18),
                      border: Border(left: BorderSide(color: p.accent, width: 2)),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
