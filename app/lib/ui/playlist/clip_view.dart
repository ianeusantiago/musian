import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/audio_editor.dart';
import '../../state/automation.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/markers.dart';
import '../../state/patterns.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../shell/ui_scale.dart';
import '../automation/curve_painter.dart';
import '../widgets/waveform.dart';
import '../windows/window_manager.dart';
import 'grid.dart';

const double kLaneLabelWidth = 120;
const double _edgePx = 6;

enum _Drag { move, trimLeft, trimRight, slip }

/// One playlist clip, positioned in the lanes Stack, with FL-style tool
/// gestures (move/trim, slice, delete, mute, select).
class ClipView extends ConsumerStatefulWidget {
  const ClipView({
    super.key,
    required this.clip,
    required this.lane,
    this.rows,
    required this.name,
    required this.fill,
    required this.ink,
    required this.edge,
  });
  final ClipModel clip;
  /// Visual row; [rows] maps rows to track indices (null = identity).
  final int lane;
  final List<int>? rows;
  final String name;
  final Color fill, ink, edge;

  @override
  ConsumerState<ClipView> createState() => _ClipViewState();
}

class _ClipViewState extends ConsumerState<ClipView> {
  _Drag? _drag;
  final _menu = MenuController();
  Offset _down = Offset.zero;
  // Preview geometry while dragging.
  int? _start, _len, _lane, _slip;
  int _slipOn = 0; // buffer length [_slip] was measured on

  /// [_slip] on the buffer the clip plays now (a stretch may land mid-drag).
  int? get _slipNow => _slip == null || !_audio || _slipOn == _c.bufferFrames || _slipOn <= 0
      ? _slip
      : (_slip! * _c.bufferFrames / _slipOn).round().clamp(0, math.max(0, _c.bufferFrames - _c.info.lengthFrames));

  ClipModel get _c => widget.clip;
  ProjectModel get _p => ref.read(projectProvider);
  PlaylistView get _v => ref.read(playlistViewProvider);

  int _frames(double px) => pxToFrame(px, _v.pxPerBeat, _p.bpm, _p.sampleRate);
  int _snap(int f) => snapBypassed ? f : snapFrame(f, _v.snap, _p.bpm, _p.sampleRate, bars: ref.read(markersProvider.notifier).bars);
  ProjectState get _ps => ref.read(projectProvider.notifier);
  bool get _audio => !_c.isPattern && !_c.isAutomation;

  /// Shown length on the grid (audio: its real length through the tempo map).
  int get _shownLen => _ps.clipEnd(_c) - _c.info.startFrame;

  /// Grid distance [d] at the clip start in frames of its content.
  int _content(int d) => _audio ? _ps.realSpan(_c.info.startFrame, _c.info.startFrame + d.abs()) * d.sign : d;
  int get _minLen => framesPerTick(_p.bpm, _p.sampleRate) * Snap.step.ticks;
  History get _h => ref.read(historyProvider.notifier);

  void _panDown(DragDownDetails d, double width) {
    _down = scaledPoint(context, d.globalPosition);
    if (_locked) {
      _drag = null;
      return;
    }
    if (_v.tool == PlaylistTool.slip) {
      _drag = _Drag.slip;
      return;
    }
    final x = d.localPosition.dx;
    _drag = x <= _edgePx
        ? _Drag.trimLeft
        : x >= width - _edgePx
        ? _Drag.trimRight
        : _Drag.move;
  }

  void _panUpdate(Offset global) {
    final delta = global - _down;
    final df = _frames(delta.dx);
    final i = _c.info;
    setState(() {
      switch (_drag) {
        case _Drag.move:
          _start = math.max(0, _snap(i.startFrame + df));
          _lane = (widget.lane + (delta.dy / kLaneHeight).round())
              .clamp(0, math.max(0, (widget.rows?.length ?? _p.tracks.length) - 1));
          _len = null;
        case _Drag.trimRight:
          var end = _snap(i.startFrame + _shownLen + df);
          if (_audio) {
            end = math.min(end, _ps.nominalFrame(_ps.realFrame(i.startFrame) + _c.bufferFrames - _c.offsetFrames));
          }
          _len = end - i.startFrame;
          _start = null;
        case _Drag.slip:
          // Content follows the mouse: the offset goes the other way.
          var off = _c.offsetFrames - _content(snapBypassed
              ? df
              : snapFrame(df.abs(), _v.snap, _p.bpm, _p.sampleRate) * df.sign);
          off = math.max(0, off);
          if (_audio) off = math.min(off, _c.bufferFrames - i.lengthFrames);
          _slip = off;
          _slipOn = _c.bufferFrames;
        case _Drag.trimLeft:
          var s = _snap(i.startFrame + df);
          s = math.max(s, _audio ? _ps.nominalFrame(math.max(0, _ps.realFrame(i.startFrame) - _c.offsetFrames)) : i.startFrame - _c.offsetFrames);
          s = math.max(s, 0);
          _start = s;
          _len = _shownLen - (s - i.startFrame);
        case null:
          break;
      }
    });
  }

  void _panEnd() {
    final i = _c.info;
    final drag = _drag;
    final start = _start, len = _len, lane = _lane, slip = _slipNow;
    setState(() => _drag = _start = _len = _lane = _slip = null);
    switch (drag) {
      case _Drag.slip:
        if (slip == null || slip == _c.offsetFrames) return;
        _h.run(TrimClipCommand(
          i.id,
          (start: i.startFrame, offset: _c.offsetFrames, length: i.lengthFrames),
          (start: i.startFrame, offset: slip, length: i.lengthFrames),
          measuredOn: _audio ? _c.bufferFrames : null,
        ));
      case _Drag.move:
        final row = lane ?? widget.lane;
        final track = _p.tracks[widget.rows == null ? row : widget.rows![row]].id;
        if (_p.tracks.firstWhere((t) => t.id == track).locked) return _lockedHint();
        final to = start ?? i.startFrame;
        if (track == i.trackId && to == i.startFrame) return;
        _h.run(MoveClipCommand(i.id, i.trackId, i.startFrame, track, to));
      case _Drag.trimLeft || _Drag.trimRight:
        if (len == null) return;
        if (len < _minLen) return; // shorter than 1 step: rejected
        final s = start ?? i.startFrame;
        if (s == i.startFrame && len == _shownLen) return;
        // Audio offset / length are real frames (rounded through the map).
        final off = math.max(0, _c.offsetFrames + (_audio ? _ps.realSpan(i.startFrame, s) : s - i.startFrame));
        final to = _audio ? math.min(_ps.realSpan(s, s + len), _c.bufferFrames - off) : len;
        _h.run(TrimClipCommand(
          i.id,
          (start: i.startFrame, offset: _c.offsetFrames, length: i.lengthFrames),
          (start: s, offset: off, length: to),
          measuredOn: _audio ? _c.bufferFrames : null,
        ));
      case null:
        break;
    }
  }

  bool get _locked => ref.read(projectProvider.notifier).clipLocked(_c.info.id);
  void _lockedHint() => ref.read(hintProvider.notifier).show('Pista travada: destrave no menu da pista');

  void _tap(TapUpDetails d) {
    final id = _c.info.id;
    final edits = _v.tool == PlaylistTool.slice || _v.tool == PlaylistTool.delete || _v.tool == PlaylistTool.mute;
    if (edits && _locked) return _lockedHint();
    // The draw tool then paints this automation (FL: last clicked clip).
    ref.read(automationsProvider.notifier).paintSource = _c.isAutomation ? _c.automation : null;
    final view = ref.read(playlistViewProvider.notifier);
    switch (_v.tool) {
      case PlaylistTool.slice:
        final at = _snap(_c.info.startFrame + _frames(d.localPosition.dx));
        _h.run(SliceClipCommand(id, at));
      case PlaylistTool.delete:
        _delete();
      case PlaylistTool.mute:
        _h.run(MuteClipCommand(id, !_c.muted));
      case PlaylistTool.select || PlaylistTool.draw || PlaylistTool.paint || PlaylistTool.slip:
        if (HardwareKeyboard.instance.isControlPressed) {
          final sel = {..._v.selection};
          sel.contains(id) ? sel.remove(id) : sel.add(id);
          view.select(sel);
        } else {
          view.select({id});
        }
    }
  }

  void _delete() {
    if (_locked) return _lockedHint();
    _h.run(DeleteClipsCommand([_c.info.id]));
    final sel = _v.selection;
    if (sel.contains(_c.info.id)) {
      ref.read(playlistViewProvider.notifier).select({...sel}..remove(_c.info.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ppb = ref.watch(playlistViewProvider.select((v) => v.pxPerBeat));
    final tool = ref.watch(playlistViewProvider.select((v) => v.tool));
    final selected = ref.watch(playlistViewProvider.select((v) => v.selection.contains(_c.info.id)));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final p = Theme.of(context).extension<MusianPalette>()!;
    double px(int f) => frameToPx(f, ppb, bpm, sr);
    final start = _start ?? _c.info.startFrame;
    ref.watch(projectProvider.select((s) => s.tempoRevision));
    final len = _len ?? _shownLen;
    final lane = _lane ?? widget.lane;
    final width = math.max(px(len), 12.0);
    final tooShort = _len != null && _len! < _minLen;
    final drags = tool == PlaylistTool.draw || tool == PlaylistTool.slip;
    final cursor = switch (tool) {
      PlaylistTool.slip => SystemMouseCursors.resizeLeftRight,
      PlaylistTool.draw => SystemMouseCursors.move,
      PlaylistTool.slice => SystemMouseCursors.precise,
      _ => SystemMouseCursors.click,
    };
    return Positioned(
      key: ValueKey('clip${_c.info.id}'),
      left: kLaneLabelWidth + px(start),
      top: lane * kLaneHeight + 3,
      width: width,
      height: kLaneHeight - 6,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          onTapUp: _tap,
          onDoubleTap: _c.isAutomation
              ? () => ref.read(windowManagerProvider.notifier).openAutomation(_c.automation)
              : null,
          onSecondaryTapUp: (d) => _c.isPattern ? _menu.open(position: d.localPosition) : _delete(),
          onPanDown: drags ? (d) => _panDown(d, width) : null,
          onPanStart: drags ? (d) => _locked ? _lockedHint() : _panUpdate(scaledPoint(context, d.globalPosition)) : null,
          onPanUpdate: drags ? (d) => _panUpdate(scaledPoint(context, d.globalPosition)) : null,
          onPanEnd: drags ? (_) => _panEnd() : null,
          onPanCancel: drags ? () => setState(() => _drag = _start = _len = _lane = _slip = null) : null,
          child: MenuAnchor(
            controller: _menu,
            menuChildren: [
              if (!_c.isPattern && !_c.isAutomation)
                MenuItemButton(
                  key: const Key('editAudio'),
                  onPressed: () => ref.read(audioEditorProvider.notifier).openClip(_c.info.id),
                  child: const Text('Editar áudio…'),
                ),
              if (_c.isPattern)
                MenuItemButton(
                key: const Key('makeUnique'),
                onPressed: () => _locked ? _lockedHint() : ref.read(patternsProvider.notifier).makeUnique(_c.info.id),
                child: const Text('Tornar único (Make unique)'),
              ),
              MenuItemButton(onPressed: _delete, child: const Text('Apagar')),
            ],
            child: Opacity(
            opacity: _c.muted ? 0.4 : (tooShort ? 0.6 : 1),
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: widget.fill,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: selected ? p.accent : widget.edge, width: selected ? 1.5 : 1),
              ),
              child: Stack(
                children: [
                  if (!_c.isPattern && !_c.isAutomation)
                    Positioned(
                      left: 2,
                      top: 1,
                      width: 14,
                      height: 14,
                      child: GestureDetector(
                        key: Key('clipMenu${_c.info.id}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _menu.open(position: const Offset(4, 16)),
                        child: Icon(Icons.arrow_drop_down, size: 14, color: widget.ink),
                      ),
                    ),
                  Positioned(
                    left: !_c.isPattern && !_c.isAutomation ? 16 : 6,
                    top: 3,
                    right: 6,
                    child: Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: TextStyle(fontSize: 10, color: widget.ink),
                    ),
                  ),
                  if (_c.isAutomation)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 15,
                      bottom: 2,
                      child: Consumer(builder: (context, ref, _) {
                        final a = ref.watch(automationsProvider
                            .select((l) => l.where((x) => x.id == _c.automation).firstOrNull));
                        final t = _c.ticks!;
                        // Clip-local ticks shown; a trim preview shifts/extends them.
                        final fpt = _c.info.lengthFrames / t.length;
                        final shift = _drag == _Drag.trimLeft ? start - _c.info.startFrame : 0;
                        final from = (_slip == null ? t.offset : _slip! / fpt) + shift / fpt;
                        final to = from + len / fpt;
                        return a == null
                            ? const SizedBox()
                            : CustomPaint(
                                painter: CurvePainter(
                                  points: a.points,
                                  from: from,
                                  to: to,
                                  color: _c.muted ? p.textMuted : widget.ink,
                                ),
                              );
                      }),
                    ),
                  if (!_c.isPattern && !_c.isAutomation)
                    Positioned(
                      left: 4,
                      right: 4,
                      top: 15,
                      bottom: 3,
                      child: Waveform(
                        peaks: _slip == null ? _c.regionPeaks : _c.copyWith(offsetFrames: _slipNow).regionPeaks,
                        color: _c.muted ? p.textMuted : widget.ink.withValues(alpha: .7),
                      ),
                    ),
                ],
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }
}
