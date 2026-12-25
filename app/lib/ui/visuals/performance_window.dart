import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/channel_rack.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart' show engineProvider;
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart' show WindowKind;
import 'look.dart';

/// Load over which the number turns red.
const kHighLoad = .85;

String lateText(int n) => n == 1 ? '1 falha' : '$n falhas';

/// Monitor de desempenho: what each channel, insert and effect costs, as a
/// share of the time a block may take; the costliest first.
class PerformanceMonitor extends ConsumerStatefulWidget {
  const PerformanceMonitor({super.key});

  @override
  ConsumerState<PerformanceMonitor> createState() => _PerformanceMonitorState();
}

class _PerformanceMonitorState extends ConsumerState<PerformanceMonitor> {
  CpuLoad _cpu = (average: 0, peak: 0, lateBlocks: 0);
  List<LoadItem> _items = const [];

  void _poll() {
    final e = ref.read(engineProvider);
    final cpu = e.cpuLoad(), items = e.cpuItems();
    setState(() {
      _cpu = cpu;
      _items = items;
    });
  }

  (String, String) _name(LoadItem x) {
    final mixer = ref.read(mixerProvider);
    String insert() => x.id < mixer.length ? mixer[x.id].name : 'Insert ${x.id}';
    switch (x.kind) {
      case LoadKind.channel:
        for (final c in ref.read(channelRackProvider)) {
          if (c.id == x.id) return ('Canal', c.name);
        }
        return ('Canal', 'Canal ${x.id}');
      case LoadKind.insert:
        return ('Insert', insert());
      case LoadKind.effect:
        final slots = x.id < mixer.length ? mixer[x.id].slots : const [];
        final fx = x.slot >= 0 && x.slot < slots.length && !slots[x.slot].isEmpty ? slots[x.slot].displayName : 'Efeito';
        return ('Efeito', '$fx — ${insert()}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final look = VisualLook.of(context);
    // An effect is part of its insert.
    final known = _items.where((x) => x.kind != LoadKind.effect).fold(0.0, (a, x) => a + x.load);
    final rows = [
      for (final x in _items) (_name(x), x.load),
      if (_items.isNotEmpty) (('', 'Outros'), math.max(0.0, _cpu.average - known)),
    ];
    final top = rows.fold(.05, (a, r) => math.max(a, r.$2));
    return SlowView(
      window: WindowKind.performance,
      detail: true,
      poll: _poll,
      child: ColoredBox(
        color: p.panel,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _figure(p, 'Média', '${(_cpu.average * 100).toStringAsFixed(0)} %', _cpu.average > kHighLoad),
                _figure(p, 'Pico', '${(_cpu.peak * 100).toStringAsFixed(0)} %', _cpu.peak > 1),
                _figure(p, 'Blocos atrasados', lateText(_cpu.lateBlocks), _cpu.lateBlocks > 0),
              ]),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: GlassScreen(
                child: rows.isEmpty
                    ? Center(child: Text('Nada soando', style: TextStyle(fontSize: 11, color: look.label)))
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemExtent: 24,
                        itemCount: rows.length,
                        itemBuilder: (_, k) => _row(look, k, rows[k].$1, rows[k].$2, top),
                      ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _figure(MusianPalette p, String name, String value, bool bad) => Padding(
        padding: const EdgeInsets.only(right: 26, left: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: TextStyle(fontSize: 10, color: p.textMuted)),
          Text(value, style: musianMono.copyWith(fontSize: 18, color: bad ? p.record : p.text)),
        ]),
      );

  Widget _row(VisualLook look, int k, (String, String) name, double load, double top) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          SizedBox(
              width: 44, child: Text(name.$1, maxLines: 1, style: TextStyle(fontSize: 10, color: look.label))),
          Expanded(
            flex: 3,
            child: Text(name.$2,
                key: Key('loadName$k'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: look.line)),
          ),
          Expanded(
            flex: 2,
            child: Container(
              height: 7,
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(color: look.grid, borderRadius: BorderRadius.circular(4)),
              child: FractionallySizedBox(
                widthFactor: (load / top).clamp(0.0, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    gradient: LinearGradient(colors: [look.soft, look.fillTop]),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 58,
            child: Text('${(load * 100).toStringAsFixed(1)} %',
                key: Key('loadValue$k'),
                textAlign: TextAlign.right,
                style: musianMono.copyWith(fontSize: 11, color: look.line)),
          ),
        ]),
      );
}
