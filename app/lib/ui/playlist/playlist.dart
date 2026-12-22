import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_rack.dart' show CompoundCommand;
import '../../state/history.dart';
import '../../state/hint.dart';
import '../../state/markers.dart';
import '../../state/patterns.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../state/time_edit.dart';
import '../../state/track_commands.dart';
import '../../theme/musian_theme.dart';
import 'clip_view.dart';
export 'clip_view.dart' show kLaneLabelWidth;

import 'file_drop.dart';
import 'grid.dart';
import 'marker_strip.dart';
import 'ruler.dart';
import 'tool_strip.dart';
import 'track_header.dart';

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
  void initState() {
    super.initState();
    _h.addListener(() {
      if (_h.hasClients && _h.offset != ref.read(playlistViewProvider).scrollPx) {
        ref.read(playlistViewProvider.notifier).setScroll(_h.offset);
      }
    });
  }

  @override
  void dispose() {
    _ownFocus.dispose();
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final dy = e.scrollDelta.dy;
    if (HardwareKeyboard.instance.isControlPressed) {
      ref
          .read(playlistViewProvider.notifier)
          .zoomAt(dy < 0 ? 1.15 : 1 / 1.15, math.max(0, e.localPosition.dx - kLaneLabelWidth));
    } else if (HardwareKeyboard.instance.isShiftPressed) {
      _scrollBy(_h, dy);
    } else {
      _scrollBy(_v, dy);
    }
  }

  void _pan(PointerPanZoomUpdateEvent e) {
    _scrollBy(_h, -e.panDelta.dx);
    _scrollBy(_v, -e.panDelta.dy);
  }

  void _scrollBy(ScrollController c, double d) {
    if (!c.hasClients) return;
    c.jumpTo((c.offset + d).clamp(0, c.position.maxScrollExtent));
  }

  /// A name field (track, marker) has the keyboard.
  static bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        (ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  final _ownFocus = FocusNode();
  FocusNode get _focusNode => widget.focusNode ?? _ownFocus;

  /// Playlist-only keys (Piano Roll / Channel Rack have their own focus):
  /// Alt+T marker at the playhead, B Paint, S Slip, Shift+G group tracks.
  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || _typing) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final k = e.logicalKey;
    final pv = ref.read(playlistViewProvider.notifier);
    if (kb.isAltPressed && !kb.isControlPressed && k == LogicalKeyboardKey.keyT) {
      ref.read(markersProvider.notifier).addAtPlayhead();
      return KeyEventResult.handled;
    }
    if (kb.isControlPressed &&
        !kb.isAltPressed &&
        (k == LogicalKeyboardKey.insert || k == LogicalKeyboardKey.delete)) {
      _timeEdit(insert: k == LogicalKeyboardKey.insert);
      return KeyEventResult.handled;
    }
    if (kb.isShiftPressed &&
        !kb.isAltPressed &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        k == LogicalKeyboardKey.keyG) {
      _group();
      return KeyEventResult.handled;
    }
    if (kb.isAltPressed || kb.isControlPressed || kb.isMetaPressed || kb.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.keyB) {
      pv.setTool(PlaylistTool.paint);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyS) {
      pv.setTool(PlaylistTool.slip);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Shift+G: groups the selected tracks (one: with the track above).
  void _group() {
    final m = ref.read(projectProvider);
    final ids = ref.read(playlistViewProvider).trackSelection;
    if (ids.isEmpty) {
      ref.read(hintProvider.notifier).show('Selecione pistas com Ctrl / Shift+clique no nome');
      return;
    }
    final cmd = ids.length == 1 ? groupWithAbove(m, ids.first) : groupTracks(m, ids);
    if (cmd != null) ref.read(historyProvider.notifier).run(cmd);
  }

  // Paint drag (kept here: a rebuild may come mid-drag).
  int? _paintLane, _paintFrom;
  double _paintX = 0;

  Offset? _bandFrom;
  Rect? _band;

  /// Empty-lane area: in the Select tool, drag draws a rubber band and a click
  /// clears the selection.
  /// Track index of visual row [r] (collapsed groups hide rows; rows past
  /// the tracks are placeholder lanes).
  int _laneOf(List<int> rows, List<TrackModel> tracks, int r) =>
      r < rows.length ? rows[r] : tracks.length + (r - rows.length);

  /// Ctrl+Insert / Ctrl+Delete: inserts or removes the ruler selection
  /// (Ctrl+drag on the ruler) as time.
  void _timeEdit({required bool insert}) {
    final loop = ref.read(projectProvider).loop;
    if (loop == null) {
      ref.read(hintProvider.notifier).show('Selecione um trecho na régua com Ctrl+arrastar');
      return;
    }
    final ps = ref.read(projectProvider.notifier);
    final a = ps.ticksOf(loop.start), b = ps.ticksOf(loop.end);
    final m = ref.read(markersProvider.notifier);
    ref.read(historyProvider.notifier).run(insert ? InsertTimeCommand(m, a, b - a) : RemoveTimeCommand(m, a, b));
  }

  /// Clips of the paint source (automation or current pattern) on [lane]
  /// from [from] until [to] frames, back to back; one undo step.
  void _paintRun(int lane, int from, int to) {
    final ps = ref.read(projectProvider.notifier);
    final autos = ref.read(automationsProvider.notifier);
    final pats = ref.read(patternsProvider.notifier);
    final src = autos.paintSource;
    final auto = src != null && autos.byId(src) != null;
    final len = ps.tickFrames(
        auto ? autos.byId(src)!.length : ref.read(patternsProvider).currentPattern.length * kPatternStepTicks);
    if (len < 1) return;
    final n = math.max(1, ((to - from) / len).ceil());
    ref.read(historyProvider.notifier).run(CompoundCommand('Paint clips', [
      for (var k = 0; k < n; k++)
        auto
            ? PaintAutomationClipCommand(autos, lane, src, from + k * len)
            : PaintPatternClipCommand(pats, lane, ref.read(patternsProvider).current, from + k * len),
    ]));
  }

  void _lockedHint() => ref.read(hintProvider.notifier).show('Pista travada: destrave no menu da pista');

  Widget _bandArea(PlaylistTool tool, List<TrackModel> tracks, List<int> rows, double ppb, double bpm, int sr) {
    int snapFloor(int f) => snapFrame(f, snapBypassed ? Snap.none : ref.read(playlistViewProvider).snap, bpm, sr,
        bars: ref.read(markersProvider.notifier).bars, floor: true);

    if (tool == PlaylistTool.paint) {
      // Paint (B): drag along a lane repeats the clip back to back.
      void begin(Offset at) {
        _paintLane = _laneOf(rows, tracks, at.dy ~/ kLaneHeight);
        _paintFrom = snapFloor(math.max(0, pxToFrame(at.dx, ppb, bpm, sr)));
        _paintX = at.dx;
      }

      void run() {
        final l = _paintLane, f0 = _paintFrom;
        _paintLane = _paintFrom = null;
        if (l == null || f0 == null) return;
        if (ref.read(projectProvider.notifier).laneLocked(l)) return _lockedHint();
        _paintRun(l, f0, math.max(f0, pxToFrame(_paintX, ppb, bpm, sr)));
      }

      return GestureDetector(
        key: const Key('paintRunArea'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTapUp: (d) {
          begin(d.localPosition);
          run();
        },
        onPanStart: (d) => begin(d.localPosition),
        onPanUpdate: (d) => _paintX = d.localPosition.dx,
        onPanEnd: (_) => run(),
      );
    }
    if (tool == PlaylistTool.draw) {
      // Paint: a clip of the current pattern at the clicked bar/beat (snap
      // floors; Alt bypasses).
      return GestureDetector(
        key: const Key('paintArea'),
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final lane = _laneOf(rows, tracks, d.localPosition.dy ~/ kLaneHeight);
          if (ref.read(projectProvider.notifier).laneLocked(lane)) return _lockedHint();
          final f = snapFloor(pxToFrame(d.localPosition.dx, ppb, bpm, sr));
          final autos = ref.read(automationsProvider.notifier);
          final src = autos.paintSource;
          if (src != null && autos.byId(src) != null) {
            autos.paintClip(lane, src, math.max(0, f));
          } else {
            ref.read(patternsProvider.notifier).paintClip(lane, math.max(0, f));
          }
        },
      );
    }
    if (tool != PlaylistTool.select) return const SizedBox.expand();
    void select(Rect r) {
      final f0 = pxToFrame(r.left, ppb, bpm, sr), f1 = pxToFrame(r.right, ppb, bpm, sr);
      final ids = <int>{};
      for (var row = 0; row < rows.length; row++) {
        final top = row * kLaneHeight, bottom = top + kLaneHeight;
        if (bottom <= r.top || top >= r.bottom) continue;
        for (final c in tracks[rows[row]].clips) {
          if (c.info.startFrame < f1 && ref.read(projectProvider.notifier).clipEnd(c) > f0) ids.add(c.info.id);
        }
      }
      ref.read(playlistViewProvider.notifier).select(ids, add: HardwareKeyboard.instance.isControlPressed);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: ref.read(playlistViewProvider.notifier).clearSelection,
      onPanDown: (d) => _bandFrom = d.localPosition,
      onPanUpdate: (d) => setState(() => _band = Rect.fromPoints(_bandFrom!, d.localPosition)),
      onPanEnd: (_) {
        if (_band != null) select(_band!);
        setState(() => _band = _bandFrom = null);
      },
      onPanCancel: () => setState(() => _band = _bandFrom = null),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(playlistViewProvider.select((v) => v.scrollPx), (_, px) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_h.hasClients || _h.offset == px) return;
        _h.jumpTo(px.clamp(0, _h.position.maxScrollExtent));
      });
    });
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tracks = ref.watch(projectProvider.select((s) => s.tracks));
    final pats = ref.watch(patternsProvider);
    final autoNames = {for (final a in ref.watch(automationsProvider)) a.id: a.name};
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final loop = ref.watch(projectProvider.select((s) => s.loop));
    final ppb = ref.watch(playlistViewProvider.select((v) => v.pxPerBeat));
    final tool = ref.watch(playlistViewProvider.select((v) => v.tool));
    final barPx = ppb * 4;
    final clipFills = [p.clipLilac, p.clipIce, p.clipPeach, p.clipGreen];
    final laneLine = dark ? const Color(0xFF23232A) : const Color(0xFFEEEDF3);
    final contentBg = dark ? const Color(0xFF1A1A20) : p.content;

    ref.watch(projectProvider.select((s) => s.tempoRevision));
    var endFrames = 0;
    for (final t in tracks) {
      for (final c in t.clips) {
        endFrames = math.max(endFrames, ref.read(projectProvider.notifier).clipEnd(c));
      }
    }
    double px(int f) => frameToPx(f, ppb, bpm, sr);

    ref.watch(markersProvider);
    final barMap = ref.read(markersProvider.notifier).bars;
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _key,
      child: Listener(
        // A click anywhere in the Playlist gives it the keyboard.
        onPointerDown: (_) {
          if (!_focusNode.hasFocus) _focusNode.requestFocus();
        },
        child: Column(
        children: [
          const ToolStrip(),
          Expanded(
            child: Listener(
              onPointerSignal: _wheel,
              onPointerPanZoomUpdate: _pan,
              child: LayoutBuilder(
                builder: (context, box) {
                  final bars = math.max(
                    ((box.maxWidth - kLaneLabelWidth) / barPx).ceil(),
                    (px(endFrames) / barPx).ceil() + 8,
                  );
                  final timeWidth = bars * barPx;
                  final width = kLaneLabelWidth + timeWidth;
                  final rows = [for (var i = 0; i < tracks.length; i++) if (!trackHidden(tracks, i)) i];
                  final lanes = math.max(rows.length + 1, _minLanes);
                  return ColoredBox(
                    color: contentBg,
                    child: Scrollbar(
                      controller: _h,
                      child: SingleChildScrollView(
                        controller: _h,
                        physics: const NeverScrollableScrollPhysics(),
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: width,
                          child: Stack(
                            children: [
                              Column(
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        width: kLaneLabelWidth,
                                        height: kMarkerStripHeight,
                                        color: dark ? const Color(0xFF1C1C22) : p.panel,
                                      ),
                                      MarkerStrip(width: timeWidth),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      Container(
                                        width: kLaneLabelWidth,
                                        height: kRulerHeight,
                                        color: dark ? const Color(0xFF202027) : p.panel,
                                      ),
                                      Ruler(width: timeWidth),
                                    ],
                                  ),
                                  Expanded(
                                    child: SingleChildScrollView(
                                      controller: _v,
                                      physics: const NeverScrollableScrollPhysics(),
                                      child: PlaylistFileDrop(
                                        laneOf: (r) => _laneOf(rows, tracks, r),
                                        child: SizedBox(
                                        height: lanes * kLaneHeight,
                                        child: Stack(
                                          children: [
                                            Positioned(
                                              left: kLaneLabelWidth,
                                              top: 0,
                                              width: timeWidth,
                                              height: lanes * kLaneHeight,
                                              child: CustomPaint(
                                                painter: GridPainter(
                                                  pxPerBeat: ppb,
                                                  bars: barMap,
                                                  bar: p.gridLine,
                                                  lane: laneLine,
                                                  loopStartPx: loop == null ? null : px(loop.start),
                                                  loopEndPx: loop == null ? null : px(loop.end),
                                                  loopColor: p.accent.withValues(alpha: .08),
                                                ),
                                              ),
                                            ),
                                            for (var r = 0; r < lanes; r++)
                                              for (final i in [_laneOf(rows, tracks, r)])
                                              Positioned(
                                                left: 0,
                                                top: r * kLaneHeight,
                                                child: i < tracks.length
                                                    ? TrackHeader(index: i, track: tracks[i])
                                                    : SizedBox(
                                                        width: kLaneLabelWidth,
                                                        height: kLaneHeight,
                                                        child: Padding(
                                                          padding: const EdgeInsets.only(left: 10),
                                                          child: Align(
                                                            alignment: Alignment.centerLeft,
                                                            child: Text(
                                                              'Track ${i + 1}',
                                                              style: TextStyle(
                                                                fontSize: 11,
                                                                color: p.textMuted.withValues(alpha: .6),
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                              ),
                                            Positioned(
                                              left: kLaneLabelWidth,
                                              top: 0,
                                              width: timeWidth,
                                              height: lanes * kLaneHeight,
                                              child: _bandArea(tool, tracks, rows, ppb, bpm, sr),
                                            ),
                                            for (var r = 0; r < rows.length; r++)
                                              for (final i in [rows[r]])
                                              for (final c in tracks[i].clips)
                                                () {
                                                  // Pattern clips: the pattern's name and colour.
                                                  final pt = c.isPattern ? pats.byId(c.pattern) : null;
                                                  final k = (pt?.colorIndex ?? tracks[i].colorIndex) % 4;
                                                  if (c.isAutomation) {
                                                    // Automation clips: one purple tone.
                                                    return ClipView(
                                                      key: ValueKey('clipview${c.info.id}'),
                                                      clip: c,
                                                      lane: r,
                                                      rows: rows,
                                                      name: autoNames[c.automation] ?? '',
                                                      fill: p.clipLilac.withValues(alpha: dark ? .35 : .55),
                                                      ink: p.accent,
                                                      edge: p.accent.withValues(alpha: .7),
                                                    );
                                                  }
                                                  return ClipView(
                                                    key: ValueKey('clipview${c.info.id}'),
                                                    clip: c,
                                                    lane: r,
                                                    rows: rows,
                                                    name: pt?.name ?? tracks[i].name,
                                                    fill: clipFills[k],
                                                    ink: (dark ? _inkDark : _inkLight)[k],
                                                    edge: (dark ? _edgeDark : _edgeLight)[k],
                                                  );
                                                }(),
                                            if (_band != null)
                                              Positioned.fromRect(
                                                rect: _band!.shift(const Offset(kLaneLabelWidth, 0)),
                                                child: IgnorePointer(
                                                  child: DecoratedBox(
                                                    decoration: BoxDecoration(
                                                      color: p.accent.withValues(alpha: .12),
                                                      border: Border.all(color: p.accent),
                                                    ),
                                                  ),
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
                              _Playhead(pxPerBeat: ppb, color: p.accent),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _Playhead extends ConsumerWidget {
  const _Playhead({required this.pxPerBeat, required this.color});
  final double pxPerBeat;
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(projectProvider.select((s) => s.positionFrames));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    return Positioned(
      key: const Key('playhead'),
      left: kLaneLabelWidth + frameToPx(pos, pxPerBeat, bpm, sr) - 1,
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
