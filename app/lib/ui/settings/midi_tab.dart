import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_settings.dart';
import '../../state/controller_links.dart';
import '../../state/midi_input.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

/// MIDI settings: the inputs plugged in, each with on/off, velocity curve and
/// pitch bend range, and a light that shows when it is played. A plain widget:
/// it stands in a dialog or in a tab of the Settings window.
class MidiTab extends ConsumerWidget {
  const MidiTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final devices = ref.watch(midiInputsProvider);
    final audioOk = ref.watch(projectProvider.select((s) => s.audioOk));
    return DefaultTextStyle(
      style: TextStyle(fontSize: 12, color: p.text),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!audioOk)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('O áudio está desligado: sem ele nada do que se toca chega ao programa.',
                  style: TextStyle(color: p.textMuted)),
            ),
          if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text('Nenhum teclado ou controlador MIDI ligado ao computador.',
                  style: TextStyle(color: p.textMuted)),
            ),
          for (final d in devices) _Device(key: ValueKey(d.id), d),
          const _Links(),
        ],
      ),
    );
  }
}

/// The project's controller links and the pickup option.
class _Links extends ConsumerWidget {
  const _Links();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final links = ref.watch(controllerLinksProvider.select((s) => s.links));
    final n = ref.read(controllerLinksProvider.notifier);
    ref.watch(appSettingsProvider.select((s) => s.get(kMidiSettings, 'pickup', true)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        GestureDetector(
          key: const Key('midiPickup'),
          behavior: HitTestBehavior.opaque,
          onTap: () => n.setPickup(!n.pickup),
          child: Row(children: [
            MenuMark.check(n.pickup),
            const SizedBox(width: 8),
            const Expanded(child: Text('Evitar saltos: o botão só pega ao passar pelo valor')),
          ]),
        ),
        const SizedBox(height: 8),
        if (links.isEmpty)
          Text('Para vincular: botão direito em um controle da tela.', style: TextStyle(fontSize: 11, color: p.textMuted))
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              child: Column(children: [
                for (final (i, l) in links.indexed)
                  SizedBox(
                    height: 22,
                    child: Row(children: [
                      Expanded(child: Text(n.nameOf(l), overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 8),
                      Text('CC ${l.cc}, canal ${l.channel + 1}', style: TextStyle(fontSize: 11, color: p.textMuted)),
                      GestureDetector(
                        key: Key('unlink-$i'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => n.unlink(l.target),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          child: Icon(Icons.close, size: 13, color: p.textMuted),
                        ),
                      ),
                    ]),
                  ),
              ]),
            ),
          ),
      ],
    );
  }
}

class _Device extends ConsumerWidget {
  const _Device(this.d, {super.key});
  final MidiDevice d;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = ref.read(midiInputsProvider.notifier);
    final caption = TextStyle(fontSize: 11, color: p.textMuted);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: p.content,
        border: Border.all(color: p.gridLine),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            key: Key('midiOn-${d.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => m.setOn(d.id, !d.on),
            child: Row(
              children: [
                MenuMark.check(d.on),
                const SizedBox(width: 8),
                Expanded(child: Text(d.name, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 8),
                _Light(device: d.handle),
              ],
            ),
          ),
          if (d.busy)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2),
              child: Text('Em uso por outro programa', style: caption),
            ),
          if (d.on) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(width: 68, child: Text('Toque', style: caption)),
                for (final (i, name) in kMidiCurveNames.indexed)
                  Flexible(child: _Choice(
                    key: Key('midiCurve-${d.id}-$i'),
                    text: name,
                    on: d.curve == i,
                    onTap: () => m.setCurve(d.id, i),
                  )),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                SizedBox(width: 68, child: Text('Pitch bend', style: caption)),
                ThinSlider(
                  width: 110,
                  key: Key('midiBend-${d.id}'),
                  value: d.bend / kMaxBendSemitones,
                  onChanged: (v) => m.setBend(d.id, (v * kMaxBendSemitones).roundToDouble()),
                ),
                const SizedBox(width: 8),
                Flexible(child: Text('±${d.bend.round()} semitons', style: caption, overflow: TextOverflow.ellipsis)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({super.key, required this.text, required this.on, required this.onTap});
  final String text;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 20,
        margin: const EdgeInsets.only(right: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? p.accent : Colors.transparent,
          border: Border.all(color: on ? p.accent : p.gridLine),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(text,
            maxLines: 1, softWrap: false, style: TextStyle(fontSize: 11, color: on ? Colors.white : p.text)),
      ),
    );
  }
}

/// Lit for a moment at each message of [device].
class _Light extends ConsumerStatefulWidget {
  const _Light({required this.device});
  final int device;

  @override
  ConsumerState<_Light> createState() => _LightState();
}

class _LightState extends ConsumerState<_Light> with SingleTickerProviderStateMixin {
  late final _glow = AnimationController(vsync: this, duration: const Duration(milliseconds: 250));
  late final _activity = ref.read(midiInputsProvider.notifier).activity;

  void _hit() {
    if (_activity.device == widget.device && widget.device > 0) _glow.reverse(from: 1);
  }

  @override
  void initState() {
    super.initState();
    _activity.addListener(_hit);
  }

  @override
  void dispose() {
    _activity.removeListener(_hit);
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return AnimatedBuilder(
      animation: _glow,
      builder: (_, _) => Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Color.lerp(p.gridLine, const Color(0xFF3FCF5E), _glow.value),
        ),
      ),
    );
  }
}
