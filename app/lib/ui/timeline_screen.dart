import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../state/project_state.dart';
import '../theme/musian_theme.dart';
import 'widgets/track_lane.dart';
import 'widgets/transport_bar.dart';

const _pxPerSecond = 60.0;

/// GarageBand-style timeline: transport on top, track headers on the left,
/// lanes with clips and a purple playhead.
class TimelineScreen extends ConsumerStatefulWidget {
  const TimelineScreen({super.key});

  @override
  ConsumerState<TimelineScreen> createState() => _TimelineScreenState();
}

class _TimelineScreenState extends ConsumerState<TimelineScreen>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final _meter = ValueNotifier<(double, double)>((0, 0));
  final _vScroll = ScrollController();

  void _onTick(Duration _) {
    ref.read(projectProvider.notifier).tick();
    final (l, r) = ref.read(engineProvider).masterPeak();
    final (pl, pr) = _meter.value;
    // Instant attack, smooth release.
    _meter.value = (math.max(l, pl * 0.9), math.max(r, pr * 0.9));
  }

  @override
  void dispose() {
    _ticker.dispose();
    _meter.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    try {
      await ref.read(projectProvider.notifier).importAudio();
    } on MusianLoadException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Não foi possível abrir este arquivo')));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(projectProvider.select((s) => s.isPlaying), (_, playing) {
      if (playing && !_ticker.isActive) {
        _ticker.start();
      } else if (!playing && _ticker.isActive) {
        _ticker.stop();
        _meter.value = (0, 0);
        ref.read(projectProvider.notifier).tick();
      }
    });
    final tracks = ref.watch(projectProvider.select((s) => s.tracks));
    final importing = ref.watch(projectProvider.select((s) => s.importing));
    final audioOk = ref.watch(projectProvider.select((s) => s.audioOk));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final pxPerFrame = _pxPerSecond / sr;

    var endFrames = sr * 60; // at least one minute of canvas
    for (final t in tracks) {
      for (final c in t.clips) {
        endFrames = math.max(endFrames, c.info.startFrame + c.info.lengthFrames + sr * 10);
      }
    }
    final laneWidth = endFrames * pxPerFrame;

    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          TransportBar(meter: _meter),
          if (!audioOk) const _AudioBanner(),
          if (importing) const LinearProgressIndicator(minHeight: 2, color: Nitrous.live),
          Expanded(
            child: SingleChildScrollView(
              controller: _vScroll,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: headerWidth,
                    child: Column(children: [
                      for (final t in tracks) TrackHeader(key: ValueKey(t.id), track: t),
                      _AddTrackButton(onPressed: importing ? null : _import),
                    ]),
                  ),
                  const VerticalDivider(width: 1, color: Nitrous.line),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: laneWidth,
                        height: tracks.length * trackHeight + trackHeight,
                        child: Stack(children: [
                          Column(children: [
                            for (final t in tracks)
                              TrackLane(
                                  key: ValueKey(t.id),
                                  track: t,
                                  pxPerFrame: pxPerFrame,
                                  width: laneWidth),
                          ]),
                          _Playhead(pxPerFrame: pxPerFrame),
                        ]),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Thin, non-blocking notice shown when the audio device is down.
class _AudioBanner extends ConsumerWidget {
  const _AudioBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Material(
        key: const Key('audioBanner'),
        color: Nitrous.panel,
        child: InkWell(
          onTap: () => ref.read(projectProvider.notifier).retryAudio(),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(children: [
              Icon(Icons.volume_off_rounded, size: 16, color: Nitrous.live),
              SizedBox(width: 8),
              Expanded(
                child: Text('Áudio indisponível — toque para tentar novamente',
                    style: TextStyle(fontSize: 12, color: Nitrous.ink)),
              ),
            ]),
          ),
        ),
      );
}

class _AddTrackButton extends StatelessWidget {
  const _AddTrackButton({required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: trackHeight,
        child: Center(
          child: IconButton.filledTonal(
            key: const Key('addTrack'),
            tooltip: 'Importar áudio',
            icon: const Icon(Icons.add_rounded),
            onPressed: onPressed,
          ),
        ),
      );
}

class _Playhead extends ConsumerWidget {
  const _Playhead({required this.pxPerFrame});
  final double pxPerFrame;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(projectProvider.select((s) => s.positionFrames));
    return Positioned(
      left: pos * pxPerFrame - 1,
      top: 0,
      bottom: 0,
      width: 2,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Nitrous.live,
            boxShadow: [BoxShadow(color: Nitrous.liveGlow, blurRadius: 6, spreadRadius: 1)],
          ),
        ),
      ),
    );
  }
}
