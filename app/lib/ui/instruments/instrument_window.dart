import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/instruments.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart';
import 'drum_pads_window.dart';
import 'instrument_controls.dart';
import 'kick_window.dart';
import 'triosc_window.dart';

/// Opens the window of instrument channel [id] in that instrument's size.
void openInstrumentWindow(WidgetRef ref, int id) {
  final rack = ref.read(channelRackProvider.notifier);
  final c = rack.byId(rack.resolve(id));
  if (c?.instrument == null) return;
  ref.read(windowManagerProvider.notifier).openInstrument(
      c!.id,
      switch (c.instrumentType) {
        kKickType => const Size(600, 412),
        kTriOscType => const Size(632, 500),
        _ => const Size(760, 450),
      });
}

/// "Trocar instrumento" entries for channel [c] (rack menu, window header).
/// [onDone] gets the channel in its place.
List<Widget> replaceInstrumentItems(WidgetRef ref, ChannelModel c, {void Function(int id)? onDone}) {
  final rack = ref.read(channelRackProvider.notifier);
  Widget item(String name, InstrumentSpec? spec) => MenuItemButton(
        onPressed: () {
          if (rack.replaceInstrument(c.id, spec)) onDone?.call(rack.resolve(c.id));
        },
        child: Text(name),
      );
  return [
    for (final s in kInstruments)
      if (c.instrument != s) item(s.name, s),
    if (!c.isSynth) item(kSynthChannelName, null),
  ];
}

/// The channel the instrument window shows (current model), or null.
final instrumentWindowChannelProvider = Provider<ChannelModel?>((ref) {
  int? raw;
  for (final w in ref.watch(windowManagerProvider)) {
    if (w.kind == WindowKind.instrument) raw = w.channel;
  }
  final list = ref.watch(channelRackProvider);
  if (raw == null) return null;
  final id = ref.read(channelRackProvider.notifier).resolve(raw);
  for (final c in list) {
    if (c.id == id && c.instrument != null) return c;
  }
  return null;
});

/// "Drum Pads — `channel name`".
String instrumentWindowTitle(WidgetRef ref) {
  final c = ref.watch(instrumentWindowChannelProvider);
  final name = c?.instrument?.name;
  return name == null || c!.name == name ? name ?? 'Instrumento' : '$name — ${c.name}';
}

/// Instrument window: presets, replacement and channel settings above the
/// controls of the channel's instrument.
class InstrumentWindowBody extends ConsumerWidget {
  const InstrumentWindowBody({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final c = ref.watch(instrumentWindowChannelProvider);
    final spec = c?.instrument;
    if (c == null || spec == null) return const SizedBox.shrink();
    final rack = ref.read(channelRackProvider.notifier);
    final windows = ref.read(windowManagerProvider.notifier);
    return Container(
      color: p.panel,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(children: [
            InstrumentMenu(spec.hasPads ? 'Kits' : 'Presets',
                key: const Key('instPresets'),
                hint: spec.hasPads ? 'Carregar um kit de fábrica' : 'Carregar um preset de fábrica',
                items: [
                  for (final name in spec.presets.keys)
                    MenuItemButton(onPressed: () => rack.applyInstrumentPreset(c.id, name), child: Text(name)),
                ]),
            const SizedBox(width: 6),
            InstrumentMenu('Trocar',
                key: const Key('instReplace'),
                hint: 'Trocar o instrumento do canal; notas e passos ficam',
                items: replaceInstrumentItems(ref, c, onDone: (id) {
                  final now = rack.byId(id);
                  now?.isSynth ?? false ? windows.openSynth(id) : openInstrumentWindow(ref, id);
                })),
            const Spacer(),
            InstrumentButton(spec.hasIns ? 'INS / Misc' : 'Misc',
                key: const Key('instSettings'),
                hint: 'Clique: configurações do canal',
                onTap: () => windows.openChannelSettings(c.id)),
          ]),
        ),
        Expanded(
          child: switch (spec.type) {
            kKickType => KickView(c),
            kTriOscType => TriOscView(c),
            _ => DrumPadsView(c),
          },
        ),
      ]),
    );
  }
}
