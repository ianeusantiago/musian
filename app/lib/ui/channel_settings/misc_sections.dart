import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_misc.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/knob.dart';

/// Channel Misc sections (FL §11.3): Níveis, Tempo, Arpejador, Eco / Fat and
/// Tracking for channel [channelId] (sampler or synth; synth channels hide
/// the Mod X / Mod Y controls). Each knob drag / click is one undo step.
/// Shown in the sampler Channel settings Misc tab and the synth window's
/// Misc tab.
class MiscSections extends ConsumerStatefulWidget {
  const MiscSections({super.key, required this.channelId});
  final int channelId;

  @override
  ConsumerState<MiscSections> createState() => _MiscSectionsState();
}

class _MiscSectionsState extends ConsumerState<MiscSections> {
  final _chord = MenuController();
  int? _dragParam;
  double? _dragFrom, _dragLive;

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  void _up(int id) {
    final n = _dragParam, from = _dragFrom;
    _dragParam = _dragFrom = _dragLive = null;
    if (n != null && from != null) _rack.commitMiscParam(id, n, from);
    setState(() {});
  }

  Widget _label(MusianPalette p, String s) => Text(s.toUpperCase(),
      style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text));

  Widget _value(MusianPalette p, int n, double v) => Text(formatMiscParam(n, v),
      key: Key('miscValue$n'), style: musianMono.copyWith(fontSize: 10, color: p.textMuted));

  static const _levelKinds = {
    MiP.levelPan: kAutoLevelPan,
    MiP.levelVol: kAutoLevelVol,
    MiP.levelModX: kAutoLevelModX,
    MiP.levelModY: kAutoLevelModY,
  };

  Widget _knob(MusianPalette p, ChannelModel c, int n, {String? hint}) {
    final spec = kMiscParams[n];
    final v = c.misc[n];
    final shown = _dragParam == n ? _dragLive ?? v : v;
    final kind = _levelKinds[n];
    Widget knob(bool automated, double? live) => Knob(
          key: Key('miscParam$n'),
          value: live == null ? shown : spec.min + live * (spec.max - spec.min),
          min: spec.min,
          max: spec.max,
          defaultValue: spec.defaultValue,
          color: KnobColor.purple,
          size: 30,
          automated: automated,
          onChanged: (x) {
            if (_dragParam == n) setState(() => _dragLive = x);
            _rack.applyMiscParam(c.id, n, x);
          },
        );
    return SizedBox(
      width: 66,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        MouseRegion(
          onEnter: (_) => _hint(hint ?? 'Arraste: ajustar  |  Shift: fino  |  Duplo clique: valor padrão'),
          onExit: (_) => _unhint(),
          child: Listener(
            onPointerDown: (_) {
              _dragParam = n;
              _dragFrom = v;
              _dragLive = v;
            },
            onPointerUp: (_) => _up(c.id),
            onPointerCancel: (_) => _up(c.id),
            child: kind != null
                ? AutomationMenu(
                    target: AutoTarget(kind, c.id),
                    name: automationName('Nível ${spec.name}', c.name),
                    norm: (v - spec.min) / (spec.max - spec.min),
                    builder: (context, automated, live) => knob(automated, live),
                  )
                : knob(false, null),
          ),
        ),
        const SizedBox(height: 4),
        _label(p, spec.name),
        const SizedBox(height: 2),
        _value(p, n, shown),
      ]),
    );
  }

  Widget _button(MusianPalette p, Key key, String text, bool on, String hint, VoidCallback onTap) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _hint(hint),
        onExit: (_) => _unhint(),
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 18,
            margin: const EdgeInsets.only(right: 2),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? p.accent : p.contentAlt,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(text, style: TextStyle(fontSize: 10, color: on ? Colors.white : p.text)),
          ),
        ),
      );

  Widget _labelled(MusianPalette p, String label, Widget child) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _label(p, label),
          const SizedBox(height: 4),
          child,
        ]),
      );

  /// − value + (whole params; one undo step per click).
  Widget _stepper(MusianPalette p, ChannelModel c, int n, String hint) {
    final v = c.misc[n];
    return _labelled(
      p,
      kMiscParams[n].name,
      Row(mainAxisSize: MainAxisSize.min, children: [
        _button(p, Key('miscStepMinus$n'), '−', false, hint, () => _rack.setMiscParam(c.id, n, v - 1)),
        SizedBox(width: 40, child: Center(child: _value(p, n, v))),
        _button(p, Key('miscStepPlus$n'), '+', false, hint, () => _rack.setMiscParam(c.id, n, v + 1)),
      ]),
    );
  }

  Widget _section(MusianPalette p, String title, List<Widget> children) => Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        decoration: BoxDecoration(
          color: p.content,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: p.gridLine),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.accent)),
          const SizedBox(height: 6),
          Wrap(spacing: 4, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: children),
        ]),
      );

  Widget _chordMenu(MusianPalette p, ChannelModel c) => _labelled(
        p,
        kMiscParams[MiP.arpChord].name,
        MenuAnchor(
          controller: _chord,
          menuChildren: [
            for (var i = 0; i < kArpChords.length; i++)
              MenuItemButton(
                  onPressed: () => _rack.setMiscParam(c.id, MiP.arpChord, i.toDouble()), child: Text(kArpChords[i])),
          ],
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint('Acorde formado a partir de cada nota'),
            onExit: (_) => _unhint(),
            child: GestureDetector(
              key: const Key('miscChord'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _chord.isOpen ? _chord.close() : _chord.open(),
              child: Container(
                height: 20,
                constraints: const BoxConstraints(minWidth: 70),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: p.contentAlt,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: p.gridLine),
                ),
                child: Text('${formatMiscParam(MiP.arpChord, c.misc[MiP.arpChord])} ▾',
                    style: TextStyle(fontSize: 11, color: p.text)),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final id = _rack.resolve(widget.channelId);
    final c = ref.watch(channelRackProvider.select((l) {
      for (final x in l) {
        if (x.id == id) return x;
      }
      return null;
    }));
    if (c == null) return const SizedBox.shrink();
    final sampler = !c.isSynth;
    final m = c.misc;
    final dir = m[MiP.arpDir].round();
    final fat = m[MiP.echoTime] == 0;
    final pp = m[MiP.echoPingPong] >= 0.5;
    return Wrap(spacing: 8, runSpacing: 8, children: [
      _section(p, 'Níveis', [
        for (final n in [MiP.levelPan, MiP.levelVol, if (sampler) MiP.levelModX, if (sampler) MiP.levelModY])
          _knob(p, c, n, hint: 'Arraste: ajuste relativo  |  Botão direito: automação'),
      ]),
      _section(p, 'Tempo', [
        _knob(p, c, MiP.gate, hint: 'Gate: limita a duração das notas (0 = desligado)'),
        _knob(p, c, MiP.shift, hint: 'Shift: atrasa o início das notas (fração de um passo)'),
        _knob(p, c, MiP.swing, hint: 'Swing do canal (passos); usa o maior entre padrão e canal'),
      ]),
      _section(p, 'Arpejador', [
        _labelled(
          p,
          kMiscParams[MiP.arpDir].name,
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (var k = 0; k < kArpDirections.length; k++)
              _button(p, Key('miscArpDir$k'), kArpDirections[k], k == dir, 'Clique: arpejador ${kArpDirections[k]}',
                  () => _rack.setMiscParam(c.id, MiP.arpDir, k.toDouble())),
          ]),
        ),
        _knob(p, c, MiP.arpSpeed, hint: 'Velocidade do arpejador (1/64 … 1 compasso)'),
        _knob(p, c, MiP.arpGate, hint: 'Duração de cada nota do arpejador'),
        _stepper(p, c, MiP.arpRange, 'Oitavas do arpejador (1–4)'),
        _chordMenu(p, c),
        _stepper(p, c, MiP.arpRepeat, 'Repetições de cada nota (1–8)'),
      ]),
      _section(p, 'Eco / Fat', [
        _stepper(p, c, MiP.echoCount, 'Número de ecos (0–10)'),
        _knob(p, c, MiP.echoTime, hint: 'Tempo entre ecos (0 = Fat: cópias sobrepostas)'),
        _labelled(
          p,
          'Modo',
          Row(mainAxisSize: MainAxisSize.min, children: [
            _button(p, const Key('miscFat'), 'Fat', fat, 'Clique: Fat (ecos sobrepostos, sem atraso)',
                () => _rack.setMiscParam(c.id, MiP.echoTime, fat ? kEchoDefaultTime : 0)),
            _button(p, Key('miscSwitch${MiP.echoPingPong}'), 'Ping-pong', pp, 'Clique: pan alterna entre ecos',
                () => _rack.setMiscParam(c.id, MiP.echoPingPong, pp ? 0 : 1)),
          ]),
        ),
        _knob(p, c, MiP.echoFeedback, hint: 'Feedback: velocidade de cada eco em relação ao anterior'),
        _knob(p, c, MiP.echoPan),
        if (sampler) _knob(p, c, MiP.echoModX),
        _knob(p, c, MiP.echoPitch, hint: 'Pitch: semitons por eco'),
      ]),
      _section(p, 'Tracking', [
        for (final n in [
          MiP.keyVol,
          MiP.keyPan,
          if (sampler) MiP.keyModX,
          if (sampler) MiP.keyModY,
          MiP.velVol,
          MiP.velPan,
          if (sampler) MiP.velModX,
          if (sampler) MiP.velModY,
        ])
          _knob(p, c, n, hint: n < MiP.velVol ? 'Nota (relativa a C5) → parâmetro' : 'Velocity → parâmetro'),
      ]),
    ]);
  }
}
