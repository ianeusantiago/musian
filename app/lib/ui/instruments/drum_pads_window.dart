import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../project/musian_file.dart' show sampleFileName;
import '../../state/browser_drag.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/instruments.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart' show audioPickerProvider;
import '../../state/sampler_settings.dart' show flNoteName;
import '../../theme/musian_theme.dart';
import '../controls/knob.dart';
import 'instrument_controls.dart';

/// Drum Pads: 4x4 grid (pad 1 bottom left; higher on the pad = harder hit) and
/// the settings of the pad clicked last.
class DrumPadsView extends ConsumerStatefulWidget {
  const DrumPadsView(this.channel, {super.key});
  final ChannelModel channel;

  @override
  ConsumerState<DrumPadsView> createState() => _DrumPadsViewState();
}

class _DrumPadsViewState extends ConsumerState<DrumPadsView> {
  int _pad = 0;

  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  int get _id => widget.channel.id;

  void _hit(int pad, double height, double y) {
    setState(() => _pad = pad);
    _rack.previewPad(_id, pad, (1 - y / height).clamp(.05, 1.0));
  }

  Future<void> _load(int pad, String path, {int layer = 0}) async {
    final hint = ref.read(hintProvider.notifier);
    try {
      await _rack.loadPadSample(_id, pad, path, layer: layer);
    } on MusianLoadException {
      hint.show('Não foi possível abrir este arquivo');
    }
  }

  Future<void> _pick(int pad, int layer) async {
    final path = await ref.read(audioPickerProvider)();
    if (path != null && mounted) await _load(pad, path, layer: layer);
  }

  Widget _padButton(MusianPalette p, int i, bool loading) {
    final c = widget.channel, sel = i == _pad;
    final light = p.content.computeLuminance() >= .3;
    return DragTarget<BrowserDrag>(
      onWillAcceptWithDetails: (d) => d.data is SampleDrag,
      onAcceptWithDetails: (d) {
        setState(() => _pad = i);
        _load(i, (d.data as SampleDrag).path);
      },
      builder: (context, over, _) => HintArea(
        'Clique: tocar (mais alto = mais forte) e editar  |  Solte um sample aqui',
        child: LayoutBuilder(
          builder: (context, box) => Listener(
            key: Key('pad$i'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) => _hit(i, box.maxHeight, e.localPosition.dy),
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.lerp(p.contentAlt, Colors.white, light ? .8 : .22)!,
                    over.isNotEmpty
                        ? Color.lerp(p.contentAlt, p.accent, .35)!
                        : (light ? Color.lerp(p.contentAlt, p.text, .1)! : p.contentAlt),
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: light ? .22 : .35),
                      offset: const Offset(0, 1.5),
                      blurRadius: 2),
                ],
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: sel || over.isNotEmpty ? p.accent : p.gridLine, width: sel ? 2 : 1),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i + 1}', style: TextStyle(fontSize: 9, color: p.textMuted)),
                const Spacer(),
                Text(loading ? 'Carregando…' : padName(c, i),
                    key: Key('padName$i'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: p.text)),
                Text(flNoteName(padNote(c.instrumentParams, i)),
                    style: musianMono.copyWith(fontSize: 9, color: p.textMuted)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _layer(MusianPalette p, int k) {
    final l = widget.channel.pads[_pad].layers[k];
    final name = l == null ? null : sampleFileName(l.path);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(children: [
        Expanded(
          child: DragTarget<BrowserDrag>(
            onWillAcceptWithDetails: (d) => d.data is SampleDrag,
            onAcceptWithDetails: (d) => _load(_pad, (d.data as SampleDrag).path, layer: k),
            builder: (context, over, _) => InstrumentButton(name ?? 'Escolher sample…',
                key: Key('padLayer$k'),
                on: over.isNotEmpty,
                hint: 'Clique: escolher o sample ${k + 1} deste pad  |  Ou solte um aqui',
                onTap: () => _pick(_pad, k)),
          ),
        ),
        const SizedBox(width: 4),
        if (l == null)
          const SizedBox(width: 114)
        else ...[
          _RangeBar(key: Key('padRange$k'), channel: _id, pad: _pad, layer: k, lo: l.lo, hi: l.hi),
          const SizedBox(width: 4),
          InstrumentButton('×',
              key: Key('padClear$k'),
              hint: 'Clique: tirar este sample',
              onTap: () => _rack.clearPadLayer(_id, _pad, k)),
        ],
      ]),
    );
  }

  Widget _editor(MusianPalette p) {
    final c = widget.channel, at = _pad * PadP.count;
    final source = padSource(c.instrumentParams, _pad);
    final pad = c.pads[_pad];
    final inserts = ref.watch(mixerProvider);
    String route(int i) => i < 0 ? 'Do canal' : (i < inserts.length ? inserts[i].name : '$i');
    Widget knob(int n, {KnobColor color = KnobColor.purple, String Function(double)? format}) =>
        InstrumentKnob(_id, at + n, color: color, size: 26, width: 58, format: format);
    return InstrumentPanel(
      title: 'Pad ${_pad + 1}: ${padName(c, _pad)}',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          InstrumentMenu('Som: ${source < kPadSources.length ? kPadSources[source] : 'Vazio'}',
              key: const Key('padSource'),
              hint: 'O que o pad toca: uma peça sintetizada ou os seus samples',
              items: [
                for (final (i, s) in kPadSources.indexed)
                  MenuItemButton(
                      onPressed: () => _rack.setInstrumentParam(_id, at + PadP.source, i / 15), child: Text(s)),
              ]),
          const SizedBox(width: 6),
          Flexible(
            child: InstrumentMenu('Mixer: ${route(pad.insert)}',
                key: const Key('padInsert'),
                hint: 'Faixa do Mixer deste pad',
                items: [
                  for (var i = -1; i < kInsertCount; i++)
                    MenuItemButton(
                        onPressed: () => _rack.setPadInsert(_id, _pad, i),
                        child: Text(i < 1 ? route(i) : '$i  ${route(i)}')),
                ]),
          ),
        ]),
        const SizedBox(height: 10),
        Wrap(runSpacing: 8, children: [
          knob(PadP.volume, color: KnobColor.yellow),
          knob(PadP.pan),
          knob(PadP.tune),
          knob(PadP.decay),
          knob(PadP.note, format: (v) => flNoteName((v * 127).round())),
          knob(PadP.choke),
          if (source != kPadSamplesSource) ...[knob(PadP.tone), knob(PadP.character)],
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: instrumentLabel(p, 'Samples por força')),
          if (pad.layers.nonNulls.length > 1)
            InstrumentButton('Dividir',
                key: const Key('padSplit'),
                hint: 'Clique: dividir as forças por igual entre os samples',
                onTap: () => _rack.splitPadLayers(_id, _pad)),
        ]),
        const SizedBox(height: 4),
        for (var k = 0; k < kPadLayers; k++) _layer(p, k),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final loading = {for (final (ch, pad) in ref.watch(padLoadingProvider)) if (ch == _id) pad};
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: Column(children: [
            for (var row = 3; row >= 0; row--)
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = row * 4; i < row * 4 + 4; i++)
                    Expanded(
                      child: Padding(
                          padding: const EdgeInsets.all(2), child: _padButton(p, i, loading.contains(i))),
                    ),
                ]),
              ),
          ]),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 320,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _editor(p),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: InstrumentKnob(_id, PadP.output, color: KnobColor.yellow),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Velocities a layer plays for: drag an end. One undo step per drag, also
/// when the bar goes away before the release.
class _RangeBar extends ConsumerStatefulWidget {
  const _RangeBar(
      {super.key, required this.channel, required this.pad, required this.layer, required this.lo, required this.hi});
  final int channel, pad, layer;
  final double lo, hi;

  @override
  ConsumerState<_RangeBar> createState() => _RangeBarState();
}

class _RangeBarState extends ConsumerState<_RangeBar> {
  static const _width = 84.0;
  double? _lo, _hi; // while dragging
  bool _low = true;
  late final ChannelRack _rack = ref.read(channelRackProvider.notifier);
  late final History _history = ref.read(historyProvider.notifier);

  void _down(PointerDownEvent e) {
    _rack.endKnobDrag();
    final x = e.localPosition.dx / _width;
    _low = (x - widget.lo).abs() < (x - widget.hi).abs();
    _history.cancelLive = _cancel;
    setState(() {
      _lo = widget.lo;
      _hi = widget.hi;
    });
  }

  void _move(PointerMoveEvent e) {
    final lo = _lo, hi = _hi;
    if (lo == null || hi == null) return;
    // Whole MIDI velocities.
    final x = ((e.localPosition.dx / _width).clamp(0.0, 1.0) * 127).round() / 127;
    setState(() => _low ? _lo = x.clamp(0.0, hi - 1 / 127) : _hi = x.clamp(lo + 1 / 127, 1.0));
  }

  void _cancel() {
    if (_lo == null) return;
    _lo = _hi = null;
    _history.cancelLive = null;
    if (mounted) setState(() {});
  }

  /// What the drag leaves, taken out of the state; null without a change.
  (double, double)? _take(_RangeBar at) {
    final lo = _lo, hi = _hi;
    if (lo == null || hi == null) return null;
    _lo = _hi = null;
    _history.cancelLive = null;
    return lo == at.lo && hi == at.hi ? null : (lo, hi);
  }

  void _commit(_RangeBar at) {
    if (_take(at) case final r?) _rack.setPadLayerRange(at.channel, at.pad, at.layer, r.$1, r.$2);
  }

  void _commitLater(_RangeBar at) {
    if (_take(at) case final r?) {
      Future.microtask(() => _rack.setPadLayerRange(at.channel, at.pad, at.layer, r.$1, r.$2));
    }
  }

  @override
  void didUpdateWidget(_RangeBar old) {
    super.didUpdateWidget(old);
    if (old.channel != widget.channel || old.pad != widget.pad) _commitLater(old);
  }

  @override
  void dispose() {
    _commitLater(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final lo = _lo ?? widget.lo, hi = _hi ?? widget.hi;
    void up(PointerEvent _) {
      _commit(widget);
      if (mounted) setState(() {});
    }

    return HintArea(
      'Força ${(lo * 127).round()} a ${(hi * 127).round()}  |  Arraste as pontas',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: up,
        onPointerCancel: up,
        child: Container(
          width: _width,
          height: 16,
          decoration: BoxDecoration(
            color: p.contentAlt,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: p.gridLine),
          ),
          alignment: Alignment.centerLeft,
          child: Container(
            margin: EdgeInsets.only(left: lo * (_width - 2)),
            width: (hi - lo) * (_width - 2),
            decoration: BoxDecoration(color: p.accent.withValues(alpha: .6), borderRadius: BorderRadius.circular(2)),
          ),
        ),
      ),
    );
  }
}
