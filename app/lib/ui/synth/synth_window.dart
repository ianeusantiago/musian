import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/synth.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../channel_settings/misc_sections.dart';
import '../controls/knob.dart';
import '../windows/window_manager.dart';

/// The synth channel the synth window shows (current model), or null.
final synthWindowChannelProvider = Provider<ChannelModel?>((ref) {
  int? raw;
  for (final w in ref.watch(windowManagerProvider)) {
    if (w.kind == WindowKind.synth) raw = w.channel;
  }
  final list = ref.watch(channelRackProvider);
  if (raw == null) return null;
  final id = ref.read(channelRackProvider.notifier).resolve(raw);
  for (final c in list) {
    if (c.id == id && c.isSynth) return c;
  }
  return null;
});

/// "Musian Synth — `channel name`".
String synthWindowTitle(WidgetRef ref) {
  final c = ref.watch(synthWindowChannelProvider);
  return c == null ? 'Musian Synth' : 'Musian Synth — ${c.name}';
}

/// Musian Synth plugin window: preset menu, then one section per block
/// (Osc 1–3, Filtro, Envelope, LFO, Voz) with purple knobs, choice
/// selectors and switches. A knob drag is one undo step, recorded on mouse-up.
/// The "Misc" tab beside the presets holds the channel Misc sections
/// ([MiscSections]: levels, time, arpeggiator, echo, vol/pan tracking).
class SynthWindowBody extends ConsumerStatefulWidget {
  const SynthWindowBody({super.key});

  @override
  ConsumerState<SynthWindowBody> createState() => _SynthWindowBodyState();
}

class _SynthWindowBodyState extends ConsumerState<SynthWindowBody> {
  final _presets = MenuController();
  double? _from;
  bool _misc = false;

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  Widget _label(MusianPalette p, String s) => Text(s.toUpperCase(),
      style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text));

  Widget _value(MusianPalette p, int n, String s) =>
      Text(s, key: Key('synthParamValue$n'), style: musianMono.copyWith(fontSize: 10, color: p.textMuted));

  Widget _knob(MusianPalette p, int id, int n, SynthParamSpec spec, double v) => SizedBox(
        width: 64,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          MouseRegion(
            onEnter: (_) => _hint('Arraste: ajustar  |  Shift: fino  |  Duplo clique: valor padrão'),
            onExit: (_) => _unhint(),
            child: Listener(
              onPointerDown: (_) => _from = v,
              onPointerUp: (_) {
                final from = _from;
                _from = null;
                if (from != null) _rack.commitSynthParam(id, n, from);
              },
              child: AutomationMenu(
                target: AutoTarget(kAutoSynthParam, id, n),
                name: automationName(spec.name, _rack.byId(id)?.name ?? kSynthChannelName),
                norm: v,
                builder: (context, automated, l) => Knob(
                  key: Key('synthParam$n'),
                  value: l ?? v,
                  defaultValue: spec.defaultValue,
                  color: KnobColor.purple,
                  size: 30,
                  automated: automated,
                  onChanged: (x) => _rack.applySynthParam(id, n, x),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          _label(p, spec.name),
          const SizedBox(height: 2),
          _value(p, n, spec.format(v)),
        ]),
      );

  /// Discrete param: one small button per choice (click = one undo step).
  Widget _choices(MusianPalette p, int id, int n, SynthParamSpec spec, double v) {
    final cur = spec.choiceIndex(v);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        _label(p, spec.name),
        const SizedBox(height: 4),
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (var k = 0; k < spec.choices.length; k++)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => _hint('Clique: ${spec.name.toLowerCase()} ${spec.choices[k]}'),
              onExit: (_) => _unhint(),
              child: GestureDetector(
                key: Key('synthChoice${n}_$k'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _rack.setSynthParam(id, n, spec.choiceValue(k)),
                child: Container(
                  height: 18,
                  margin: const EdgeInsets.only(right: 2),
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: k == cur ? p.accent : p.contentAlt,
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: p.gridLine),
                  ),
                  child: Text(spec.choices[k],
                      style: TextStyle(fontSize: 10, color: k == cur ? Colors.white : p.text)),
                ),
              ),
            ),
        ]),
      ]),
    );
  }

  Widget _switch(MusianPalette p, int id, int n, SynthParamSpec spec, double v) {
    final on = v >= 0.5;
    return SizedBox(
      width: 64,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => _hint('Clique: ligar/desligar ${spec.name}'),
          onExit: (_) => _unhint(),
          child: GestureDetector(
            key: Key('synthSwitch$n'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _rack.setSynthParam(id, n, on ? 0 : 1),
            child: Container(
              width: 34,
              height: 18,
              padding: const EdgeInsets.all(2),
              alignment: on ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: on ? p.accent : p.contentAlt,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: p.gridLine),
              ),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(shape: BoxShape.circle, color: on ? Colors.white : p.textMuted),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        _label(p, spec.name),
        const SizedBox(height: 2),
        _value(p, n, spec.format(v)),
      ]),
    );
  }

  Widget _section(MusianPalette p, ChannelModel c, String title, List<int> idx) => Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        decoration: BoxDecoration(
          color: p.content,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: p.gridLine),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.accent)),
          const SizedBox(height: 6),
          Wrap(spacing: 2, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: [
            for (final n in idx)
              if (kSynthParams[n].choices.isNotEmpty)
                _choices(p, c.id, n, kSynthParams[n], c.synthParams[n])
              else if (kSynthParams[n].toggle)
                _switch(p, c.id, n, kSynthParams[n], c.synthParams[n])
              else
                _knob(p, c.id, n, kSynthParams[n], c.synthParams[n]),
          ]),
        ]),
      );

  Widget _tab(MusianPalette p, String s, bool misc, Key key) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _misc = misc),
          child: Container(
            height: 22,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _misc == misc ? p.content : p.contentAlt,
              border: Border(bottom: BorderSide(color: _misc == misc ? p.accent : p.gridLine, width: 2)),
            ),
            child: Text(s, style: TextStyle(fontSize: 11, color: p.text)),
          ),
        ),
      );

  Widget _header(MusianPalette p, ChannelModel c) => Row(children: [
        _tab(p, 'Synth', false, const Key('synthTabMain')),
        _tab(p, 'Misc', true, const Key('synthTabMisc')),
        const SizedBox(width: 10),
        MenuAnchor(
          controller: _presets,
          menuChildren: [
            for (final name in kSynthPresets.keys)
              MenuItemButton(onPressed: () => _rack.loadSynthPreset(c.id, name), child: Text(name)),
          ],
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint('Carregar um preset de fábrica'),
            onExit: (_) => _unhint(),
            child: GestureDetector(
              key: const Key('synthPresets'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _presets.isOpen ? _presets.close() : _presets.open(),
              child: Container(
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.contentAlt,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: p.gridLine),
                ),
                child: Text('Presets ▾', style: TextStyle(fontSize: 11, color: p.text)),
              ),
            ),
          ),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final c = ref.watch(synthWindowChannelProvider);
    if (c == null) return const SizedBox.shrink();
    return Container(
      color: p.panel,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(10, 8, 10, 4), child: _header(p, c)),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
            child: _misc
                ? MiscSections(channelId: c.id)
                : Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final (title, idx) in kSynthSections) _section(p, c, title, idx),
                  ]),
          ),
        ),
      ]),
    );
  }
}
