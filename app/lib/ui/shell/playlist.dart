import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../widgets/waveform.dart';

const double kRulerHeight = 22;
const double kLaneHeight = 44;
const double kLaneLabelWidth = 120;
const double kBarWidth = 100;
const int _minLanes = 12;

// Clip ink/border per palette slot (mockup v4 `.c1`..`.c4`).
const _inkLight = [Color(0xFF5A2D82), Color(0xFF2B6F8E), Color(0xFFB2501A), Color(0xFF2F7A3B)];
const _edgeLight = [Color(0xFFD6C6F0), Color(0xFFC7E2EE), Color(0xFFF3D2BD), Color(0xFFCDE9D1)];
const _inkDark = [Color(0xFFE3D6FF), Color(0xFFBFE6F6), Color(0xFFFFD3B8), Color(0xFFC7F0CF)];
const _edgeDark = [Color(0x59C9B6FF), Color(0x597FC8E8), Color(0x66F26A1B), Color(0x5978D28C)];

/// Song playlist (mockup v4 `.main`): ruler, lanes, clips and playhead.
class Playlist extends ConsumerStatefulWidget {
  const Playlist({super.key, this.focusNode});
  final FocusNode? focusNode;

  @override
  ConsumerState<Playlist> createState() => _PlaylistState();
}

class _PlaylistState extends ConsumerState<Playlist> {
  final _h = ScrollController();
  final _v = ScrollController();

  @override
  void dispose() {
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tracks = ref.watch(projectProvider.select((s) => s.tracks));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final framesPerBar = sr * 240 / bpm;
    final pxPerFrame = kBarWidth / framesPerBar;
    final clipFills = [p.clipLilac, p.clipIce, p.clipPeach, p.clipGreen];
    final rulerBg = dark ? const Color(0xFF202027) : p.panel;
    final rulerLine = dark ? p.panel : const Color(0xFFDDDAE4);
    final laneLine = dark ? const Color(0xFF23232A) : const Color(0xFFEEEDF3);
    final contentBg = dark ? const Color(0xFF1A1A20) : p.content;

    var endFrames = 0;
    for (final t in tracks) {
      for (final c in t.clips) {
        endFrames = math.max(endFrames, c.info.startFrame + c.info.lengthFrames);
      }
    }

    return Focus(
      focusNode: widget.focusNode,
      child: LayoutBuilder(
        builder: (context, box) {
          final bars = math.max(
            ((box.maxWidth - kLaneLabelWidth) / kBarWidth).ceil(),
            (endFrames / framesPerBar).ceil() + 8,
          );
          final width = kLaneLabelWidth + bars * kBarWidth;
          final lanes = math.max(tracks.length + 1, _minLanes);
          return ColoredBox(
            color: contentBg,
            child: Scrollbar(
              controller: _h,
              child: SingleChildScrollView(
                controller: _h,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          // Ruler
                          Container(
                            height: kRulerHeight,
                            decoration: BoxDecoration(
                              color: rulerBg,
                              border: Border(bottom: BorderSide(color: rulerLine)),
                            ),
                            child: Row(
                              children: [
                                const SizedBox(width: kLaneLabelWidth),
                                for (var b = 1; b <= bars; b++)
                                  SizedBox(
                                    width: kBarWidth,
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Text(
                                        '$b',
                                        style: musianMono.copyWith(
                                          fontSize: 10,
                                          color: p.textMuted,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: SingleChildScrollView(
                              controller: _v,
                              child: SizedBox(
                                height: lanes * kLaneHeight,
                                child: CustomPaint(
                                  painter: _GridPainter(p.gridLine, laneLine),
                                  child: Stack(
                                    children: [
                                      for (var i = 0; i < lanes; i++)
                                        Positioned(
                                          left: 10,
                                          top: i * kLaneHeight,
                                          height: kLaneHeight,
                                          width: kLaneLabelWidth - 14,
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child: Text(
                                              i < tracks.length ? tracks[i].name : 'Track ${i + 1}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: i < tracks.length
                                                    ? (dark
                                                          ? const Color(0xFFB9B5C4)
                                                          : const Color(0xFF444444))
                                                    : p.textMuted.withValues(alpha: .6),
                                              ),
                                            ),
                                          ),
                                        ),
                                      for (var i = 0; i < tracks.length; i++)
                                        for (final c in tracks[i].clips)
                                          Positioned(
                                            key: ValueKey('clip${c.info.id}'),
                                            left: kLaneLabelWidth + c.info.startFrame * pxPerFrame,
                                            top: i * kLaneHeight + 3,
                                            width: math.max(c.info.lengthFrames * pxPerFrame, 12),
                                            height: kLaneHeight - 6,
                                            child: _Clip(
                                              name: tracks[i].name,
                                              clip: c,
                                              fill: clipFills[tracks[i].colorIndex % 4],
                                              ink: (dark
                                                  ? _inkDark
                                                  : _inkLight)[tracks[i].colorIndex % 4],
                                              edge: (dark
                                                  ? _edgeDark
                                                  : _edgeLight)[tracks[i].colorIndex % 4],
                                            ),
                                          ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      _Playhead(pxPerFrame: pxPerFrame, color: p.accent),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.bar, this.lane);
  final Color bar, lane;

  @override
  void paint(Canvas canvas, Size size) {
    final bp = Paint()..color = bar;
    for (var x = kLaneLabelWidth + kBarWidth - 1; x < size.width; x += kBarWidth) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), bp);
    }
    final lp = Paint()..color = lane;
    for (var y = kLaneHeight - 1; y < size.height; y += kLaneHeight) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), lp);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.bar != bar || old.lane != lane;
}

class _Clip extends StatelessWidget {
  const _Clip({
    required this.name,
    required this.clip,
    required this.fill,
    required this.ink,
    required this.edge,
  });
  final String name;
  final ClipModel clip;
  final Color fill, ink, edge;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: edge),
    ),
    child: Stack(
      children: [
        Positioned(
          left: 6,
          top: 3,
          right: 6,
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: TextStyle(fontSize: 10, color: ink),
          ),
        ),
        Positioned(
          left: 4,
          right: 4,
          top: 15,
          bottom: 3,
          child: Waveform(peaks: clip.peaks, color: ink.withValues(alpha: .7)),
        ),
      ],
    ),
  );
}

class _Playhead extends ConsumerWidget {
  const _Playhead({required this.pxPerFrame, required this.color});
  final double pxPerFrame;
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(projectProvider.select((s) => s.positionFrames));
    return Positioned(
      key: const Key('playhead'),
      left: kLaneLabelWidth + pos * pxPerFrame - 1,
      top: 0,
      bottom: 0,
      width: 2,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            boxShadow: [BoxShadow(color: color, blurRadius: 10)],
          ),
        ),
      ),
    );
  }
}
