import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../chrome/glass_panel.dart';
import '../controls/knob.dart';
import 'menu_bar.dart' show BarScroll;

const double kToolbarHeight = 52;
const _grape = Color(0xFF5A2D82);

/// Glass transport bar (mockup v4 `.toolbar`). VOL/PITCH/SWING are UI state
/// only for now; the engine wiring comes in a later plan.
class ShellToolbar extends ConsumerStatefulWidget {
  const ShellToolbar({super.key, required this.meter});

  /// Smoothed master peak (left, right), 0..1.
  final ValueListenable<(double, double)> meter;

  @override
  ConsumerState<ShellToolbar> createState() => _ShellToolbarState();
}

class _ShellToolbarState extends ConsumerState<ShellToolbar> {
  bool _song = false;
  bool _metronome = false;
  double _vol = .8, _pitch = 0, _swing = 0;

  @override
  Widget build(BuildContext context) {
    final playing = ref.watch(projectProvider.select((s) => s.isPlaying));
    final pos = ref.watch(projectProvider.select((s) => s.positionFrames));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final project = ref.read(projectProvider.notifier);
    return SizedBox(
      height: kToolbarHeight,
      child: GlassPanel(
        child: BarScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    _Pill(
                      key: const Key('patSong'),
                      text: _song ? 'SONG ◂ PAT' : 'PAT ▸ SONG',
                      onTap: () => setState(() => _song = !_song),
                    ),
                    const SizedBox(width: 10),
                    _RoundButton(
                      key: const Key('play'),
                      fill: playing
                          ? Theme.of(context).extension<MusianPalette>()!.accent
                          : Colors.white,
                      icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      iconColor: playing ? Colors.white : _grape,
                      onTap: project.togglePlay,
                    ),
                    const SizedBox(width: 10),
                    _RoundButton(
                      key: const Key('stop'),
                      icon: Icons.stop_rounded,
                      onTap: () {
                        if (ref.read(projectProvider).isPlaying) project.togglePlay();
                      },
                    ),
                    const SizedBox(width: 10),
                    const _RoundButton(
                      key: Key('record'),
                      fill: Color(0xFFF26A1B),
                      icon: Icons.circle,
                      iconSize: 11,
                      onTap: null,
                    ),
                    const SizedBox(width: 10),
                    _Visor(time: _fmtTime(pos, sr), bpm: bpm, onBpmTap: () => _editBpm(bpm)),
                    const SizedBox(width: 10),
                    _labelled(
                      'VOL',
                      Knob(
                        value: _vol,
                        defaultValue: .8,
                        color: KnobColor.yellow,
                        onChanged: (v) => setState(() => _vol = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _labelled(
                      'PITCH',
                      Knob(
                        value: _pitch,
                        min: -1,
                        max: 1,
                        defaultValue: 0,
                        color: KnobColor.purple,
                        onChanged: (v) => setState(() => _pitch = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _labelled(
                      'SWING',
                      Knob(
                        value: _swing,
                        defaultValue: 0,
                        color: KnobColor.orange,
                        onChanged: (v) => setState(() => _swing = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _Pill(
                      text: '♩ Metrônomo',
                      active: _metronome,
                      onTap: () => setState(() => _metronome = !_metronome),
                    ),
                    const SizedBox(width: 10),
                    const _Pill(text: 'Pattern 1 ▾'),
                  ],
                ),
                Row(
                  children: [
                    const SizedBox(width: 10),
                    _Meter(meter: widget.meter),
                    const SizedBox(width: 10),
                    const _Pill(text: 'CPU —', dark: true, mono: true),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Widget _labelled(String label, Widget knob) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      knob,
      const SizedBox(height: 1),
      Text(label, style: const TextStyle(color: Colors.white, fontSize: 8, letterSpacing: .8)),
    ],
  );

  static String _fmtTime(int frames, int sr) {
    final cs = frames * 100 ~/ sr;
    final m = cs ~/ 6000, s = cs ~/ 100 % 60, c = cs % 100;
    return '$m:${s.toString().padLeft(2, '0')}:${c.toString().padLeft(2, '0')}';
  }

  static String _fmtBpm(double b) =>
      b == b.roundToDouble() ? b.toStringAsFixed(0) : b.toStringAsFixed(1);

  Future<void> _editBpm(double current) async {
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
    if (value == null || !mounted) return;
    if (!ref.read(projectProvider.notifier).setBpm(value)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('BPM inválido (20–999)')));
    }
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.text,
    this.onTap,
    this.active = false,
    this.dark = false,
    this.mono = false,
  });
  final String text;
  final VoidCallback? onTap;
  final bool active, dark, mono;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: Colors.white,
      fontSize: 12,
      shadows: const [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
    );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: dark
              ? const Color(0x40000000)
              : Colors.white.withValues(alpha: active ? .42 : .22),
        ),
        child: Text(text, style: mono ? musianMono.merge(style) : style),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.fill,
    this.iconColor = Colors.white,
    this.iconSize = 18,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final Color? fill;
  final Color iconColor;
  final double iconSize;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fill ?? Colors.white.withValues(alpha: .2),
        boxShadow: const [BoxShadow(color: Color(0x591E003C), blurRadius: 6, offset: Offset(0, 2))],
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: .6))),
      ),
      child: Icon(icon, size: iconSize, color: iconColor),
    ),
  );
}

/// CRT time readout with phosphor glow; tap the BPM to edit it.
class _Visor extends StatelessWidget {
  const _Visor({required this.time, required this.bpm, required this.onBpmTap});
  final String time;
  final double bpm;
  final VoidCallback onBpmTap;

  @override
  Widget build(BuildContext context) {
    const phos = Color(0xFFC9B6FF);
    const glow = [Shadow(color: Color(0xCCC9B6FF), blurRadius: 8)];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D0A14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: .15)),
        boxShadow: const [BoxShadow(color: Color(0x99753BBD), blurRadius: 14, spreadRadius: -6)],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            time,
            key: const Key('visor'),
            style: musianMono.copyWith(fontSize: 22, color: phos, shadows: glow),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            key: const Key('bpm'),
            onTap: onBpmTap,
            child: Text(
              '${_ShellToolbarState._fmtBpm(bpm)} BPM',
              style: musianMono.copyWith(
                fontSize: 10,
                color: phos.withValues(alpha: .7),
                shadows: glow,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.meter});
  final ValueListenable<(double, double)> meter;

  @override
  Widget build(BuildContext context) => Container(
    width: 120,
    height: 10,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: const Color(0x59000000),
      borderRadius: BorderRadius.circular(5),
    ),
    child: ValueListenableBuilder<(double, double)>(
      valueListenable: meter,
      builder: (context, v, _) {
        final level = (v.$1 > v.$2 ? v.$1 : v.$2).clamp(0.0, 1.0);
        return Align(
          alignment: Alignment.centerLeft,
          child: ClipRect(
            child: Align(
              key: const Key('masterMeter'),
              alignment: Alignment.centerLeft,
              widthFactor: level,
              child: const SizedBox(
                width: 120,
                height: 10,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF9EE6A8), Color(0xFFF2C230), Color(0xFFF26A1B)],
                      stops: [0, .8, 1],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
