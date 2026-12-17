import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import 'waveform.dart';

const trackHeight = 84.0;
const headerWidth = 180.0;

/// Left column cell: name, volume, mute/solo.
class TrackHeader extends ConsumerWidget {
  const TrackHeader({super.key, required this.track});
  final TrackModel track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.read(projectProvider.notifier);
    return Container(
      height: trackHeight,
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
      decoration: const BoxDecoration(
        color: Nitrous.surface,
        border: Border(bottom: BorderSide(color: Nitrous.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                  color: Nitrous.trackColor(track.colorIndex), shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(track.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600, color: Nitrous.ink)),
            ),
            _Toggle(label: 'M', on: track.mute, onTap: () => n.toggleMute(track.id)),
            _Toggle(label: 'S', on: track.solo, onTap: () => n.toggleSolo(track.id)),
          ]),
          SizedBox(
            height: 30,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                activeTrackColor: Nitrous.ink,
                inactiveTrackColor: Nitrous.line,
                thumbColor: Nitrous.ink,
                overlayShape: SliderComponentShape.noOverlay,
              ),
              child: Slider(value: track.volume, onChanged: (v) => n.setVolume(track.id, v)),
            ),
          ),
        ],
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 24,
          height: 24,
          margin: const EdgeInsets.only(left: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? Nitrous.live : Nitrous.panel,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : Nitrous.inkMuted)),
        ),
      );
}

/// One horizontal lane with its clips. Clips drag horizontally.
class TrackLane extends ConsumerWidget {
  const TrackLane({
    super.key,
    required this.track,
    required this.pxPerFrame,
    required this.width,
  });

  final TrackModel track;
  final double pxPerFrame;
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Container(
        height: trackHeight,
        width: width,
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Nitrous.line)),
        ),
        child: Stack(children: [
          for (final c in track.clips)
            _ClipView(
              key: ValueKey(c.info.id),
              clip: c,
              color: Nitrous.trackColor(track.colorIndex),
              pxPerFrame: pxPerFrame,
              onMoved: (start) =>
                  ref.read(projectProvider.notifier).moveClip(c.info.id, track.id, start),
            ),
        ]),
      );
}

class _ClipView extends StatefulWidget {
  const _ClipView({
    super.key,
    required this.clip,
    required this.color,
    required this.pxPerFrame,
    required this.onMoved,
  });

  final ClipModel clip;
  final Color color;
  final double pxPerFrame;
  final ValueChanged<int> onMoved;

  @override
  State<_ClipView> createState() => _ClipViewState();
}

class _ClipViewState extends State<_ClipView> {
  double _dx = 0;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final info = widget.clip.info;
    final left = (info.startFrame * widget.pxPerFrame + _dx).clamp(0.0, double.infinity);
    final w = (info.lengthFrames * widget.pxPerFrame).clamp(8.0, double.infinity);
    final dark = HSLColor.fromColor(widget.color).withLightness(0.35).toColor();
    return Positioned(
      left: left,
      top: 6,
      bottom: 6,
      width: w,
      child: GestureDetector(
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (d) => setState(() => _dx += d.delta.dx),
        onHorizontalDragEnd: (_) {
          final start = (left / widget.pxPerFrame).round();
          setState(() {
            _dx = 0;
            _dragging = false;
          });
          widget.onMoved(start);
        },
        child: Container(
          decoration: BoxDecoration(
            color: widget.color,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
                color: _dragging ? Nitrous.live : dark.withValues(alpha: 0.25),
                width: _dragging ? 2 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: Waveform(peaks: widget.clip.peaks, color: dark.withValues(alpha: 0.7)),
        ),
      ),
    );
  }
}
