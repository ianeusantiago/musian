import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart';
import '../../state/visuals.dart';
import '../../theme/musian_theme.dart';
import '../visuals/levels.dart';
import '../visuals/look.dart';
import '../visuals/scope.dart';
import '../visuals/spectrogram.dart';
import '../visuals/spectrum.dart';
import '../visuals/stereo.dart';
import '../windows/window_manager.dart' show WindowKind;
import 'fx_knob.dart';

/// Body of the Visualizador: the views to choose from, the one on, and what
/// can be set for it. All of it are parameters of the effect.
class VisualizerPanel extends ConsumerStatefulWidget {
  const VisualizerPanel({super.key, required this.insert, required this.slot});
  final int insert, slot;

  @override
  ConsumerState<VisualizerPanel> createState() => _VisualizerPanelState();
}

class _VisualizerPanelState extends ConsumerState<VisualizerPanel> {
  VisualModel? _model;
  int _view = -1;

  int get _i => widget.insert;
  int get _k => widget.slot;
  Mixer get _mx => ref.read(mixerProvider.notifier);

  @override
  void didUpdateWidget(VisualizerPanel old) {
    super.didUpdateWidget(old);
    // The effect moved, or another one shows here.
    if (old.insert == _i && old.slot == _k) return;
    _view = -1;
    if (_measuring) {
      _hub.holdMoved((old.insert, old.slot), (_i, _k));
      _measuring = _hub.held == (_i, _k);
    }
  }

  late final VisualHub _hub = ref.read(visualHubProvider);

  /// Níveis was shown: its measure goes on as long as this window is open.
  bool _measuring = false;

  @override
  void dispose() {
    if (_measuring) _hub.hold(null);
    _model?.dispose();
    super.dispose();
  }

  VisualModel _make(int view) {
    final at = (_i, _k);
    return switch (view) {
      0 => ScopeModel(at),
      1 => SpectrumModel(at),
      2 => SpectrogramModel(at),
      3 => StereoModel(at),
      _ => LevelsModel(at),
    };
  }

  /// The parameters, with the automated ones as they are now.
  List<double> _values(List<double> stored) {
    final auto = ref.watch(automationsProvider.select((l) => [
          for (final a in l)
            if (a.target.kind == kAutoFxParam && a.target.a == _i && a.target.b == _k) a.target.c
        ].join(',')));
    if (auto.isEmpty || !ref.watch(projectProvider.select((s) => s.isPlaying && s.songMode))) return stored;
    ref.watch(projectProvider.select((s) => s.positionFrames));
    final e = ref.read(engineProvider), out = [...stored];
    for (final n in auto.split(',').map(int.parse)) {
      final v = e.automationValue(kAutoFxParam, _i, _k, n);
      if (v >= 0 && n < out.length) out[n] = v;
    }
    return out;
  }

  /// One undo step.
  void _set(int param, double v) {
    final from = ref.read(mixerProvider)[_i].slots[_k].params[param];
    if (from != v && _mx.applyFxParam(_i, _k, param, v)) _mx.commitFxParam(_i, _k, param, from);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final look = VisualLook.of(context);
    final stored = ref.watch(mixerProvider.select((m) => m[_i].slots[_k])).params;
    if (stored.length <= kVisZoom) return const SizedBox.shrink();
    final v = _values(stored);
    final view = visViewOf(v[kVisView]);
    if (view != _view) {
      _view = view;
      final old = _model;
      _model = _make(view);
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    if (view == 4 && !_measuring) {
      _measuring = true;
      _hub.hold((_i, _k));
    }
    final m = _model!;
    switch (m) {
      case ScopeModel():
        m
          ..timeMs = visTimeMsOf(v[kVisTime])
          ..trigger = v[kVisTrigger] >= .5
          ..gain = math.pow(10, visZoomDbOf(v[kVisZoom]) / 20).toDouble();
      case SpectrumModel():
        m
          ..fft = visFftOf(v[kVisFft])
          ..slope = visSlopeOf(v[kVisSlope])
          ..hold = v[kVisHold] >= .5
          ..floorDb = visFloorOf(v[kVisFloor]);
      case SpectrogramModel():
        m
          ..fft = visFftOf(v[kVisFft])
          ..floorDb = visFloorOf(v[kVisFloor]);
    }
    m.refresh();
    final painter = switch (m) {
      ScopeModel() => ScopePainter(m, look),
      SpectrumModel() => SpectrumPainter(m, look),
      SpectrogramModel() => SpectrogramPainter(m, look),
      StereoModel() => StereoPainter(m, look),
      LevelsModel() => LevelsPainter(m, look),
      _ => null,
    };
    final options = _options(p, view, stored);
    return ColoredBox(
      color: p.panel,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: LayoutBuilder(
          builder: (context, c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _Choices(
                name: 'visView',
                texts: kVisViews,
                on: visViewOf(stored[kVisView]),
                onPick: (n) => _set(kVisView, n / (kVisViews.length - 1)),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: VisualView(
                model: m,
                window: WindowKind.effect,
                child: GlassScreen(
                  key: Key('visScreen$view'),
                  child: CustomPaint(size: Size.infinite, painter: painter),
                ),
              ),
            ),
            if (c.maxHeight >= 150 && options.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 36,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: options),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  List<Widget> _options(MusianPalette p, int view, List<double> v) => switch (view) {
        0 => [_knob(p, kVisTime, v), _switch(kVisTrigger, 'visTrigger', v), _knob(p, kVisZoom, v)],
        1 => [
            _pick(p, 'visFft', kVisFft, ['2048', '4096', '8192'], v),
            _pick(p, 'visSlope', kVisSlope, ['0', '3', '4,5'], v),
            _switch(kVisHold, 'visHold', v),
            _knob(p, kVisFloor, v),
          ],
        2 => [_pick(p, 'visFft', kVisFft, ['2048', '4096', '8192'], v), _knob(p, kVisFloor, v)],
        4 => [
            _Pill(
              key: const Key('visReset'),
              text: 'Reiniciar',
              on: false,
              hint: 'Recomeça o integrado e o pico verdadeiro',
              onTap: () => _hub.resetLoudness((_i, _k)),
            ),
          ],
        _ => const [],
      };

  FxParamSpec _spec(int n) => fxType(kVisualizerType)!.params[n];

  Widget _knob(MusianPalette p, int n, List<double> v) => Padding(
        padding: const EdgeInsets.only(right: 18),
        child: Row(children: [
          FxParamKnob(insert: _i, slot: _k, param: n, size: 28),
          const SizedBox(width: 7),
          SizedBox(
            width: 58,
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_spec(n).name, maxLines: 1, softWrap: false, style: TextStyle(fontSize: 10, height: 1.3, color: p.textMuted)),
                  Text(_spec(n).format(v[n]),
                      key: Key('fxParamValue$n'), maxLines: 1, softWrap: false, style: musianMono.copyWith(fontSize: 10, height: 1.3, color: p.text)),
                ]),
          ),
        ]),
      );

  Widget _pick(MusianPalette p, String key, int n, List<String> texts, List<double> v) => Padding(
        padding: const EdgeInsets.only(right: 18),
        child: Row(children: [
          Text(n == kVisSlope ? 'Inclinação dB/oit' : _spec(n).name,
              style: TextStyle(fontSize: 10, color: p.textMuted)),
          const SizedBox(width: 7),
          _Choices(
            name: key,
            texts: texts,
            hint: _spec(n).note,
            on: (v[n] * (texts.length - 1)).round(),
            onPick: (x) => _set(n, x / (texts.length - 1)),
          ),
        ]),
      );

  Widget _switch(int n, String key, List<double> v) => Padding(
        padding: const EdgeInsets.only(right: 18),
        child: _Pill(
          key: Key(key),
          text: _spec(n).name,
          on: v[n] >= .5,
          hint: _spec(n).note,
          onTap: () => _set(n, v[n] >= .5 ? 0 : 1),
        ),
      );
}

/// Buttons in one piece of plastic, one of them on.
class _Choices extends StatelessWidget {
  const _Choices({required this.name, required this.texts, required this.on, required this.onPick, this.hint});
  final String name;
  final List<String> texts;
  final int on;
  final ValueChanged<int> onPick;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Container(
      decoration: BoxDecoration(
        color: p.contentAlt,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: p.gridLine),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (n, t) in texts.indexed)
          _Pill(key: Key('$name$n'), text: t, on: n == on, bare: true, hint: hint, onTap: () => onPick(n)),
      ]),
    );
  }
}

class _Pill extends ConsumerWidget {
  const _Pill(
      {super.key, required this.text, required this.on, required this.onTap, this.bare = false, this.hint});
  final String text;
  final bool on, bare;
  final VoidCallback onTap;
  final String? hint;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: hint == null ? null : (_) => ref.read(hintProvider.notifier).show(hint!),
      onExit: hint == null ? null : (_) => ref.read(hintProvider.notifier).clear(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 24,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: on || bare ? null : p.contentAlt,
            border: on || bare ? null : Border.all(color: p.gridLine),
            // Purple plastic, lit from above.
            gradient: on
                ? const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFB07BF0), Color(0xFF8443D6), Color(0xFF7434C6)],
                    stops: [0, .5, 1])
                : null,
            boxShadow: on ? const [BoxShadow(color: Color(0x40753BBD), blurRadius: 5, offset: Offset(0, 1))] : null,
          ),
          child: Text(text, style: TextStyle(fontSize: 11, height: 1, color: on ? Colors.white : p.text)),
        ),
      ),
    );
  }
}
