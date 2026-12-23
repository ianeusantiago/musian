import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/project_state.dart';
import '../../state/sampler_settings.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../channel_rack/channel_knob.dart';
import '../controls/knob.dart';
import '../widgets/waveform.dart';
import '../windows/window_manager.dart';
import 'envelope_graph.dart';
import 'misc_sections.dart';

part 'ins_tab.dart';

/// The sampler or instrument channel the Channel settings window shows, or null.
final channelSettingsChannelProvider = Provider<ChannelModel?>((ref) {
  int? raw;
  for (final w in ref.watch(windowManagerProvider)) {
    if (w.kind == WindowKind.channelSettings) raw = w.channel;
  }
  final list = ref.watch(channelRackProvider);
  if (raw == null) return null;
  final id = ref.read(channelRackProvider.notifier).resolve(raw);
  for (final c in list) {
    if (c.id == id && !c.isSynth && (!c.isInstrument || c.instrument != null)) return c;
  }
  return null;
});

/// "Canal — `channel name`".
String channelSettingsTitle(WidgetRef ref) {
  final c = ref.watch(channelSettingsChannelProvider);
  return c == null ? 'Canal' : 'Canal — ${c.name}';
}

const kLoopHint =
    'Loop: o sample repete enquanto a nota está pressionada '
    '(um passo do Channel Rack toca por um passo)';

/// FL-like Channel settings (§11.1–11.3, §12): tabs "Sample" (waveform with
/// start / loop markers, loop, declick, reverse, keyboard), "INS"
/// (envelopes, LFOs, filter) and "Misc" (levels, time, arpeggiator, echo,
/// tracking — see [MiscSections] — then polyphony, porta, cut groups). Each drag is one undo step (mouse-up).
class ChannelSettingsBody extends ConsumerStatefulWidget {
  const ChannelSettingsBody({super.key});

  @override
  ConsumerState<ChannelSettingsBody> createState() => _ChannelSettingsBodyState();
}

class _ChannelSettingsBodyState extends ConsumerState<ChannelSettingsBody> {
  int _tab = 0;

  /// INS target shown (0 pan … 4 pitch); opens on VOL.
  int _insTarget = 1;
  final _filterType = MenuController();
  final _declick = MenuController();
  final _root = MenuController();

  // Live drag: param -> (value at pointer-down, continuous knob value).
  int? _dragParam;
  double? _dragFrom;
  double? _dragLive;

  String? _peaksPath;
  Float32List _peaks = Float32List(0);

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  Future<void> _loadPeaks(String path) async {
    _peaksPath = path;
    final e = ref.read(engineProvider);
    final h = await e.editOpen(path);
    if (h <= 0) return;
    try {
      final len = e.editLength(h);
      final ch = e.editInfo(h)?.channels ?? 1;
      if (len <= 0) return;
      const bins = 400;
      final raw = e.editPeaks(h, 0, len, bins);
      if (raw.length < bins * ch * 2) return;
      final mono = Float32List(bins * 2);
      for (var b = 0; b < bins; b++) {
        mono[b * 2] = raw[b * ch * 2];
        mono[b * 2 + 1] = raw[b * ch * 2 + 1];
      }
      if (mounted && _peaksPath == path) setState(() => _peaks = mono);
    } finally {
      e.editClose(h);
    }
  }

  void _down(int n, double v) {
    _dragParam = n;
    _dragFrom = v;
    _dragLive = v;
  }

  void _up(int id) {
    final n = _dragParam, from = _dragFrom;
    _dragParam = _dragFrom = _dragLive = null;
    if (n != null && from != null) _rack.commitSamplerParam(id, n, from);
    setState(() {});
  }

  Widget _label(MusianPalette p, String s) => Text(
    s.toUpperCase(),
    style: TextStyle(fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text),
  );

  void _selectInsTarget(int t) => setState(() => _insTarget = t);

  /// Short label (INS params drop the target prefix of their undo name).
  String _name(int n) => n >= kSamplerParams.length ? insLabel(n) : kSamplerParams[n].name;

  /// Automation target + name of a knob, if it has one.
  (AutoTarget, String)? _autoOf(ChannelModel c, int n) {
    if (n == insFilter(InsP.modX)) return (AutoTarget(kAutoModX, c.id), 'Mod X');
    if (n == insFilter(InsP.modY)) return (AutoTarget(kAutoModY, c.id), 'Mod Y');
    return null;
  }

  Widget _value(MusianPalette p, int n, double v) => Text(
    formatSamplerParam(n, v, ref.read(channelSettingsChannelProvider)?.samplerParams),
    key: Key('csValue$n'),
    style: musianMono.copyWith(fontSize: 10, color: p.textMuted),
  );

  Widget _knob(MusianPalette p, ChannelModel c, int n, {String? hint}) {
    final spec = kAllSamplerParams[n];
    final auto = _autoOf(c, n);
    final v = c.samplerParams[n];
    final shown = _dragParam == n ? _dragLive ?? v : v;
    Widget knob(bool automated, double? live) => Knob(
      key: Key('csParam$n'),
      value: live == null ? shown : spec.min + live * (spec.max - spec.min),
      min: spec.min,
      max: spec.max,
      defaultValue: spec.defaultValue,
      color: KnobColor.purple,
      size: 30,
      automated: automated,
      onChanged: (x) {
        if (_dragParam == n) setState(() => _dragLive = x);
        _rack.applySamplerParam(c.id, n, x);
      },
    );
    return SizedBox(
      width: 66,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            onEnter: (_) => _hint(hint ?? 'Arraste: ajustar  |  Shift: fino  |  Duplo clique: valor padrão'),
            onExit: (_) => _unhint(),
            child: n == SmP.pitchCents
                ? ChannelKnob(c, ChannelKnobParam.pitch,
                    knobKey: Key('csParam$n'), size: 30, color: KnobColor.purple)
                : Listener(
                    onPointerDown: (_) => _down(n, v),
                    onPointerUp: (_) => _up(c.id),
                    onPointerCancel: (_) => _up(c.id),
                    child: auto != null
                        ? AutomationMenu(
                            target: auto.$1,
                            name: automationName(auto.$2, c.name),
                            norm: (v - spec.min) / (spec.max - spec.min),
                            builder: (context, automated, live) => knob(automated, live),
                          )
                        : knob(false, null),
                  ),
          ),
          const SizedBox(height: 4),
          _label(p, _name(n)),
          const SizedBox(height: 2),
          _value(p, n, shown),
        ],
      ),
    );
  }

  Widget _switch(MusianPalette p, ChannelModel c, int n, {String? hint}) {
    final spec = kAllSamplerParams[n];
    final on = c.samplerParams[n] >= 0.5;
    return SizedBox(
      width: 66,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint(hint ?? 'Clique: ligar/desligar ${spec.name}'),
            onExit: (_) => _unhint(),
            child: GestureDetector(
              key: Key('csSwitch$n'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _rack.setSamplerParam(c.id, n, on ? 0 : 1),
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
          _label(p, _name(n)),
          const SizedBox(height: 2),
          _value(p, n, c.samplerParams[n]),
        ],
      ),
    );
  }

  /// Dropdown button (declick mode, root note).
  Widget _dropdown(
    MusianPalette p,
    ChannelModel c,
    int n,
    MenuController ctl,
    Key key,
    List<(int, String)> items,
    String hint,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(p, _name(n)),
        const SizedBox(height: 4),
        MenuAnchor(
          controller: ctl,
          style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(200, 300))),
          menuChildren: [
            for (final (v, s) in items)
              MenuItemButton(onPressed: () => _rack.setSamplerParam(c.id, n, v.toDouble()), child: Text(s)),
          ],
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _hint(hint),
            onExit: (_) => _unhint(),
            child: GestureDetector(
              key: key,
              behavior: HitTestBehavior.opaque,
              onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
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
                child: Text(
                  '${formatSamplerParam(n, c.samplerParams[n])} ▾',
                  style: TextStyle(fontSize: 11, color: p.text),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(MusianPalette p, String title, List<Widget> children) => Container(
    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
    decoration: BoxDecoration(
      color: p.content,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: p.gridLine),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.accent),
        ),
        const SizedBox(height: 6),
        Wrap(spacing: 4, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: children),
      ],
    ),
  );

  /// Waveform strip with draggable start (yellow) and loop (purple) markers.
  Widget _wave(MusianPalette p, ChannelModel c) => SizedBox(
    height: 70,
    child: LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth - 10; // markers stay inside the hit area
        final ps = c.samplerParams;
        final loopOn = ps[SmP.loopOn] >= 0.5;
        Widget marker(int n, Color color, String hint) {
          final v = ps[n];
          return Positioned(
            left: (v * w).clamp(0, w),
            top: 0,
            bottom: 0,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeLeftRight,
              onEnter: (_) => _hint(hint),
              onExit: (_) => _unhint(),
              child: Listener(
                key: Key('csMarker$n'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _down(n, v),
                onPointerMove: (e) {
                  if (_dragParam != n || w <= 0) return;
                  final live = (_dragLive ?? v) + e.delta.dx / w;
                  _dragLive = live;
                  var x = live.clamp(0.0, 1.0);
                  final cur = _rack.byId(c.id)?.samplerParams ?? ps;
                  if (n == SmP.loopStart) x = x.clamp(0.0, cur[SmP.loopEnd]);
                  if (n == SmP.loopEnd) x = x.clamp(cur[SmP.loopStart], 1.0);
                  _rack.applySamplerParam(c.id, n, x);
                },
                onPointerUp: (_) => _up(c.id),
                onPointerCancel: (_) => _up(c.id),
                child: SizedBox(
                  width: 10,
                  child: Center(child: Container(width: 2, color: color)),
                ),
              ),
            ),
          );
        }

        return Stack(
          children: [
            Positioned(
              left: 5,
              right: 5,
              top: 0,
              bottom: 0,
              child: Container(
                key: const Key('csWave'),
                decoration: BoxDecoration(
                  color: p.contentAlt,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: p.gridLine),
                ),
                child: Stack(
                  children: [
                    if (loopOn)
                      Positioned(
                        left: ps[SmP.loopStart] * w,
                        width: ((ps[SmP.loopEnd] - ps[SmP.loopStart]) * w).clamp(0.0, double.infinity),
                        top: 0,
                        bottom: 0,
                        child: Container(color: const Color(0xFF9650F0).withValues(alpha: .18)),
                      ),
                    Positioned.fill(
                      child: Transform.flip(
                        flipX: ps[SmP.reverse] >= 0.5,
                        child: Waveform(peaks: _peaks, color: p.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            marker(SmP.loopStart, const Color(0xFF9650F0), 'Arraste: início do loop'),
            marker(SmP.loopEnd, const Color(0xFF9650F0), 'Arraste: fim do loop'),
            marker(SmP.startOffset, const Color(0xFFF2C94C), 'Arraste: ponto de início do sample'),
          ],
        );
      },
    ),
  );

  Widget _sampleTab(MusianPalette p, ChannelModel c) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _wave(p, c),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _section(p, 'Sample', [
            _knob(p, c, SmP.startOffset),
            _switch(p, c, SmP.reverse),
            _dropdown(p, c, SmP.declick, _declick, const Key('csDeclick'), [
              for (var i = 0; i < kDeclickModes.length; i++) (i, kDeclickModes[i]),
            ], 'Rampa de entrada/saída para evitar cliques'),
          ]),
          _section(p, 'Loop', [
            _switch(p, c, SmP.loopOn, hint: kLoopHint),
            _switch(p, c, SmP.pingPong, hint: 'Clique: loop vai e volta (ping-pong)'),
            _knob(p, c, SmP.loopStart, hint: kLoopHint),
            _knob(p, c, SmP.loopEnd, hint: kLoopHint),
          ]),
          _section(p, 'Teclado', [
            _dropdown(p, c, SmP.rootNote, _root, const Key('csRoot'), [
              for (var m = 0; m <= 127; m++) (m, flNoteName(m)),
            ], 'Nota em que o sample toca sem alteração (C5 = original)'),
            _knob(p, c, SmP.fineCents),
            _knob(p, c, SmP.pitchCents, hint: 'Arraste: pitch ±2 semitons  |  Botão direito: automação'),
          ]),
        ],
      ),
    ],
  );

  Widget _miscTab(MusianPalette p, ChannelModel c) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      MiscSections(channelId: c.id),
      const SizedBox(height: 8),
      if (c.isInstrument)
        _section(p, 'Pitch e slide', [
          _knob(p, c, SmP.pitchCents, hint: 'Arraste: pitch ±2 semitons  |  Botão direito: automação'),
          _knob(p, c, SmP.slideMs, hint: 'Tempo do portamento'),
        ])
      else
        _polyTab(p, c),
    ],
  );

  Widget _polyTab(MusianPalette p, ChannelModel c) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      _section(p, 'Polifonia', [
        _knob(p, c, SmP.maxVoices, hint: 'Máximo de vozes (∞ = sem limite); a mais antiga é cortada'),
        _switch(p, c, SmP.mono, hint: 'Clique: mono (uma voz por vez)'),
        _switch(p, c, SmP.porta, hint: 'Clique: portamento (desliza entre notas)'),
        _knob(p, c, SmP.slideMs, hint: 'Tempo do portamento'),
      ]),
      _section(p, 'Grupos de corte', [
        _knob(p, c, SmP.cutGroup, hint: 'Este canal corta os canais cortados por este grupo'),
        _knob(p, c, SmP.cutBy, hint: 'Este canal é cortado por notas deste grupo'),
      ]),
    ],
  );

  Widget _tabButton(MusianPalette p, int i, int tab, String s, Key key) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _tab = i),
      child: Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tab == i ? p.content : p.contentAlt,
          border: Border(bottom: BorderSide(color: tab == i ? p.accent : p.gridLine, width: 2)),
        ),
        child: Text(s, style: TextStyle(fontSize: 11, color: p.text)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final c = ref.watch(channelSettingsChannelProvider);
    if (c == null) return const SizedBox.shrink();
    // Instruments have no sample, and only some have INS.
    final first = !c.isInstrument ? 0 : (c.instrument!.hasIns ? 1 : 2);
    final tab = _tab < first ? first : _tab;
    if (c.path != _peaksPath && c.path.isNotEmpty) {
      _peaks = Float32List(0);
      _peaksPath = c.path;
      final path = c.path;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPeaks(path);
      });
    }
    return Container(
      color: p.panel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
            child: Row(
              children: [
                if (first == 0) _tabButton(p, 0, tab, 'Sample', const Key('csTabSample')),
                if (first <= 1) _tabButton(p, 1, tab, 'INS', const Key('csTabIns')),
                _tabButton(p, 2, tab, 'Misc', const Key('csTabMisc')),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: switch (tab) {
                0 => _sampleTab(p, c),
                1 => _insTab(p, c),
                _ => _miscTab(p, c),
              },
            ),
          ),
        ],
      ),
    );
  }
}
