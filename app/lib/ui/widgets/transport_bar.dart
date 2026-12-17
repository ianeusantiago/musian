import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';

/// "bar.beat" (1-based, 4/4) for a frame position.
String formatBarBeat(int frames, double bpm, int sampleRate) {
  final framesPerBeat = sampleRate * 60.0 / bpm;
  final beats = (frames / framesPerBeat).floor();
  return '${(beats ~/ 4 + 1).toString().padLeft(3, '0')}.${beats % 4 + 1}';
}

/// Top bar: play/stop, BPM, mono position visor and master meter.
class TransportBar extends ConsumerWidget {
  const TransportBar({super.key, required this.meter});

  /// Smoothed master level (left, right), 0..1.
  final ValueNotifier<(double, double)> meter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(projectProvider.select((s) => s.isPlaying));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final pos = ref.watch(projectProvider.select((s) => s.positionFrames));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: Nitrous.surface,
        border: Border(bottom: BorderSide(color: Nitrous.line)),
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('play'),
            iconSize: 30,
            color: playing ? Nitrous.live : Nitrous.ink,
            tooltip: playing ? 'Parar' : 'Tocar',
            icon: Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded),
            onPressed: () => ref.read(projectProvider.notifier).togglePlay(),
          ),
          const SizedBox(width: 12),
          _Visor(text: formatBarBeat(pos, bpm, sr), live: playing),
          const SizedBox(width: 12),
          InkWell(
            key: const Key('bpm'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => _editBpm(context, ref, bpm),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Text('${_fmtBpm(bpm)} BPM', style: Nitrous.mono.copyWith(fontSize: 15)),
            ),
          ),
          const Spacer(),
          _MasterMeter(meter: meter),
        ],
      ),
    );
  }

  static String _fmtBpm(double b) => b == b.roundToDouble() ? b.toStringAsFixed(0) : b.toStringAsFixed(1);

  Future<void> _editBpm(BuildContext context, WidgetRef ref, double current) async {
    final ctl = TextEditingController(text: _fmtBpm(current));
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Andamento'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(suffixText: 'BPM'),
          onSubmitted: (v) => Navigator.pop(ctx, double.tryParse(v.replaceAll(',', '.'))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text.replaceAll(',', '.'))),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (value == null) return;
    if (!ref.read(projectProvider.notifier).setBpm(value) && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('BPM inválido (20–999)')));
    }
  }
}

class _Visor extends StatelessWidget {
  const _Visor({required this.text, required this.live});
  final String text;
  final bool live;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Nitrous.panel,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          key: const Key('visor'),
          style: Nitrous.mono.copyWith(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: live ? Nitrous.live : Nitrous.ink,
            shadows: live ? [Shadow(color: Nitrous.liveGlow, blurRadius: 8)] : null,
          ),
        ),
      );
}

class _MasterMeter extends StatelessWidget {
  const _MasterMeter({required this.meter});
  final ValueNotifier<(double, double)> meter;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<(double, double)>(
        valueListenable: meter,
        builder: (context, v, _) => SizedBox(
          width: 120,
          height: 18,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [_bar(v.$1), _bar(v.$2)],
          ),
        ),
      );

  Widget _bar(double level) => ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: level.clamp(0.0, 1.0),
          minHeight: 5,
          backgroundColor: Nitrous.panel,
          color: level >= 1.0 ? const Color(0xFFD93B2B) : Nitrous.live,
        ),
      );
}
