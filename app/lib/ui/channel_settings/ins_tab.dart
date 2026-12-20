part of 'channel_settings_window.dart';

/// Envelope LED (FL: orange when the envelope is on).
const kInsLedOn = Color(0xFFFF8A2B);

/// INS tab (§12): target buttons (PAN VOL MOD X MOD Y PITCH), the target's
/// envelope (not for PAN) and LFO, and the channel filter (Mod X = cutoff,
/// Mod Y = resonance).
extension _InsTab on _ChannelSettingsBodyState {
  Widget _insTab(MusianPalette p, ChannelModel c) {
    final t = _insTarget;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (var i = 0; i < kInsTargetLabels.length; i++) _insTargetButton(p, i),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (t != 0) _envPanel(p, c, t),
            _lfoPanel(p, c, t),
            _filterPanel(p, c),
          ],
        ),
      ],
    );
  }

  Widget _insTargetButton(MusianPalette p, int i) {
    final sel = _insTarget == i;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _hint(i == 0
            ? 'Clique: LFO do panning (o panning não tem envelope)'
            : 'Clique: envelope e LFO de ${kInsTargetLabels[i]}'),
        onExit: (_) => _unhint(),
        child: GestureDetector(
          key: Key('insTarget$i'),
          behavior: HitTestBehavior.opaque,
          onTap: () => _selectInsTarget(i),
          child: Container(
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: sel ? p.accent : p.contentAlt,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(
              kInsTargetLabels[i],
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: sel ? Colors.white : p.text,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _envLed(MusianPalette p, ChannelModel c, int t) {
    final n = insEnv(t, InsP.on);
    final on = c.samplerParams[n] >= 0.5;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _hint('Clique: ligar/desligar o envelope de ${kInsTargetLabels[t]}'),
      onExit: (_) => _unhint(),
      child: GestureDetector(
        key: const Key('insEnvLed'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _rack.setSamplerParam(c.id, n, on ? 0 : 1),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: on ? kInsLedOn : p.contentAlt,
              border: Border.all(color: on ? kInsLedOn : p.gridLine),
            ),
          ),
        ),
      ),
    );
  }

  Widget _envPanel(MusianPalette p, ChannelModel c, int t) {
    return Container(
      key: const Key('insEnvPanel'),
      child: _section(p, 'Envelope ${kInsTargetLabels[t]}', [
        _envLed(p, c, t),
        SizedBox(
          width: 300,
          height: 60,
          child: CustomPaint(
            key: const Key('insEnvGraph'),
            painter: EnvelopeGraphPainter.of(
              c.samplerParams,
              t,
              line: kInsLedOn,
              grid: p.gridLine,
              fill: kInsLedOn,
            ),
          ),
        ),
        for (final q in [InsP.delay, InsP.attack, InsP.hold, InsP.decay, InsP.sustain, InsP.release])
          _knob(p, c, insEnv(t, q)),
        for (final q in [InsP.attackTension, InsP.decayTension, InsP.releaseTension])
          _knob(p, c, insEnv(t, q), hint: 'Arraste: curva do segmento (centro = linear)'),
        if (t != 1)
          _knob(p, c, insEnv(t, InsP.amount),
              hint: t == 4
                  ? 'Arraste: quanto o envelope muda o pitch (±12 semitons)'
                  : 'Arraste: quanto o envelope muda ${kInsTargetLabels[t]}'),
        _switch(p, c, insEnv(t, InsP.tempo), hint: 'Clique: tempos em batidas do projeto (BPM)'),
      ]),
    );
  }

  Widget _shapeButton(MusianPalette p, ChannelModel c, int t, int i) {
    final n = insLfo(t, InsP.lfoShape);
    final sel = c.samplerParams[n].round() == i;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _hint('Clique: forma do LFO — ${kLfoShapes[i]}'),
      onExit: (_) => _unhint(),
      child: GestureDetector(
        key: Key('insShape$i'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _rack.setSamplerParam(c.id, n, i.toDouble()),
        child: Container(
          width: 26,
          height: 20,
          margin: const EdgeInsets.only(right: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: sel ? p.accent : p.contentAlt,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: p.gridLine),
          ),
          child: Text(
            const ['∿', '/\\', '⊓'][i],
            style: TextStyle(fontSize: 11, color: sel ? Colors.white : p.text),
          ),
        ),
      ),
    );
  }

  Widget _lfoPanel(MusianPalette p, ChannelModel c, int t) => Container(
    key: const Key('insLfoPanel'),
    child: _section(p, 'LFO ${kInsTargetLabels[t]}', [
      _knob(p, c, insLfo(t, InsP.lfoAmount),
          hint: 'Arraste: profundidade do LFO (negativo inverte a fase)'),
      _knob(p, c, insLfo(t, InsP.lfoSpeed)),
      _knob(p, c, insLfo(t, InsP.lfoDelay), hint: 'Arraste: tempo até o LFO começar'),
      _knob(p, c, insLfo(t, InsP.lfoAttack), hint: 'Arraste: tempo até a profundidade total'),
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < 3; i++) _shapeButton(p, c, t, i)]),
          const SizedBox(height: 4),
          _label(p, 'Forma'),
        ],
      ),
      _switch(p, c, insLfo(t, InsP.lfoTempo), hint: 'Clique: velocidade sincronizada ao tempo'),
      _switch(p, c, insLfo(t, InsP.lfoGlobal),
          hint: 'Clique: global (uma fase por canal) ou reiniciar a cada nota'),
    ]),
  );

  Widget _filterPanel(MusianPalette p, ChannelModel c) => _section(p, 'Filtro', [
    _knob(p, c, insFilter(InsP.modX), hint: 'Arraste: corte do filtro (Mod X)  |  Botão direito: automação'),
    _knob(p, c, insFilter(InsP.modY),
        hint: 'Arraste: ressonância do filtro (Mod Y)  |  Botão direito: automação'),
    _dropdown(p, c, insFilter(InsP.filterType), _filterType, const Key('insFilterType'), [
      for (var i = 0; i < kFilterTypes.length; i++) (i, kFilterTypes[i]),
    ], 'Tipo do filtro do canal'),
  ]);
}
