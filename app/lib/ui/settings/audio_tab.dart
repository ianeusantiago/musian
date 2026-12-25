import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/audio_output.dart';
import '../../theme/musian_theme.dart';
import '../../theme/settings.dart';
import 'controls.dart';

const _modeNames = {
  OutputMode.shared: 'Compartilhado',
  OutputMode.lowLatency: 'Baixa latência',
  OutputMode.exclusive: 'Exclusivo',
};

const _modeHints = {
  OutputMode.shared: 'O som se mistura ao dos outros programas; aceita qualquer taxa',
  OutputMode.lowLatency: 'Compartilhado, com blocos menores: responde mais rápido',
  OutputMode.exclusive: 'Só o Musian usa o dispositivo: a menor latência, sem som dos outros programas',
};

/// `5,3 ms`.
String framesInMs(int frames, int rate) =>
    '${(frames * 1000 / rate).toStringAsFixed(1).replaceAll('.', ',')} ms';

/// Sizes to offer from [c]: every step when they are few, else some, each
/// about a third larger than the one before.
List<int> bufferSizes(OutputCaps c) {
  if (c.min <= 0) return const [];
  if (c.step <= 0 || c.max <= c.min) return [c.min];
  int fit(num v) => c.min + ((v - c.min) / c.step).round() * c.step;
  if ((c.max - c.min) ~/ c.step < 12) return [for (var v = c.min; v <= c.max; v += c.step) v];
  final out = {c.min, if (c.defaultFrames >= c.min && c.defaultFrames <= c.max) c.defaultFrames, fit(c.max) > c.max ? fit(c.max) - c.step : fit(c.max)};
  for (var base = 64; base <= c.max; base *= 2) {
    for (final v in [base, base * 3 ~/ 2]) {
      if (v >= c.min && v <= c.max) out.add(fit(v).clamp(c.min, c.max));
    }
  }
  return out.toList()..sort();
}

class AudioTab extends ConsumerStatefulWidget {
  const AudioTab({super.key});

  @override
  ConsumerState<AudioTab> createState() => _AudioTabState();
}

class _AudioTabState extends ConsumerState<AudioTab> {
  @override
  void initState() {
    super.initState();
    // Asks the driver: after the tab is on screen, never in a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(audioOutputProvider.notifier).refresh();
    });
  }

  (String, bool) _state(AudioOutputModel m, MusianSettings s) {
    final st = m.status;
    final why = st.error == null ? '' : ' ${outputErrorText(st.error!)}.';
    return switch (st.state) {
      OutputState.running => ('Funcionando em ${st.deviceName}', false),
      OutputState.substitute => ('Usando ${st.deviceName} (${_modeNames[st.mode]!.toLowerCase()}) no lugar do escolhido.$why', true),
      OutputState.lost => ('Sem som.$why O Musian continua tentando.', true),
      OutputState.stopped => ('O áudio está parado', true),
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = ref.watch(audioOutputProvider);
    final s = ref.watch(settingsProvider);
    final out = ref.read(audioOutputProvider.notifier), set = ref.read(settingsProvider.notifier);
    final o = s.output, st = m.status, rate = st.sampleRate;
    final caps = m.caps[o.mode];
    final (text, alert) = _state(m, s);
    final here = m.devices.any((d) => d.id == o.deviceId);
    final sizes = caps == null || caps.error != null ? const <int>[] : bufferSizes(caps);
    String size(int f) => '$f  (${framesInMs(f, rate)})';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingGroup('Saída', [
        SettingRow(
          'Dispositivo',
          SettingSelect<String?>(
            key: const Key('set-device'),
            value: o.deviceId,
            text: o.deviceId == null
                ? 'Padrão do Windows'
                : m.devices.where((d) => d.id == o.deviceId).firstOrNull?.name ??
                    '${s.outputName.isEmpty ? 'Dispositivo' : s.outputName}${m.devices.isEmpty ? '' : ' (desconectado)'}',
            items: [
              (null, 'Padrão do Windows'),
              for (final d in m.devices) (d.id, d.name),
              if (o.deviceId != null && !here) (o.deviceId, '${s.outputName} (desconectado)'),
            ],
            // Another device may not have these sizes.
            onChanged: (id) => out.choose(OutputChoice(deviceId: id, mode: o.mode)),
          ),
          note: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.only(top: 4, right: 6),
              decoration: BoxDecoration(shape: BoxShape.circle, color: alert ? p.record : p.meterGreen),
            ),
            Expanded(child: SettingNote(text, alert: alert)),
          ]),
        ),
        SettingRow(
          'Modo',
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (final mode in OutputMode.values)
              SettingButton(
                _modeNames[mode]!,
                key: Key('set-mode-${mode.name}'),
                selected: o.mode == mode,
                hint: _modeHints[mode],
                onTap: o.mode != mode && m.caps[mode]?.error != null
                    ? null
                    : () => out.choose(OutputChoice(deviceId: o.deviceId, mode: mode)),
              ),
          ]),
          note: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final mode in OutputMode.values)
              if (m.caps[mode]?.error case final e?) SettingNote('${_modeNames[mode]}: ${outputErrorText(e)}'),
          ]),
        ),
        SettingRow(
          'Buffer',
          SettingSelect<int>(
            key: const Key('set-buffer'),
            value: o.bufferFrames,
            text: o.bufferFrames == 0 ? 'Automático' : size(o.bufferFrames),
            items: [(0, 'Automático'), for (final f in sizes) (f, size(f))],
            onChanged: (f) => out.choose(OutputChoice(deviceId: o.deviceId, mode: o.mode, bufferFrames: f)),
            hint: 'Menor: responde mais rápido. Maior: menos falhas em projetos pesados',
          ),
          note: st.bufferFrames > 0
              ? SettingNote('Em uso: ${size(st.bufferFrames)}  |  Latência medida: '
                  '${st.latencyFrames > 0 ? framesInMs(st.latencyFrames, rate) : 'medindo…'}')
              : null,
        ),
        if (m.refused case final e?)
          Padding(
            padding: const EdgeInsets.only(left: 130, bottom: 8),
            child: SettingNote(outputErrorText(e), alert: true),
          ),
        Padding(
          padding: const EdgeInsets.only(left: 130, bottom: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SettingButton('Testar som',
                key: const Key('set-test'), hint: 'Um som à esquerda e outro à direita', onTap: out.testSound),
          ),
        ),
      ]),
      SettingGroup('Motor', [
        SettingRow(
          'Taxa de amostragem',
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (final hz in kSampleRates)
              SettingButton('${(hz / 1000).toString().replaceAll('.0', '').replaceAll('.', ',')} kHz',
                  key: Key('set-rate-$hz'), selected: s.sampleRate == hz, onTap: () => set.setSampleRate(hz)),
          ]),
          note: s.sampleRate == rate
              ? null
              : Column(
                  key: const Key('set-rate-later'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SettingNote('Vale a partir da próxima abertura do Musian. O projeto aberto não muda.'),
                    if (caps != null && caps.rates.isNotEmpty && !caps.rates.contains(s.sampleRate))
                      SettingNote('O dispositivo não aceita esta taxa no modo ${_modeNames[o.mode]!.toLowerCase()}.',
                          alert: true),
                  ],
                ),
        ),
      ]),
      SettingGroup('Gravação', [
        SettingRow(
          'Compensar latência',
          SettingSlider(
            key: const Key('set-latency'),
            value: s.latencyCompMs.toDouble(),
            min: -200,
            max: 200,
            step: 1,
            text: '${s.latencyCompMs} ms',
            hint: 'Ajuste fino da posição do que é gravado',
            onChanged: (v) => set.setLatencyCompMs(v.round()),
          ),
        ),
      ]),
    ]);
  }
}
