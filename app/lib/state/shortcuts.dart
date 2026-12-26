import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Where a shortcut works. The general ones work everywhere; the others only
/// in their window.
enum ShortcutSection {
  file('Arquivo'),
  edit('Editar'),
  transport('Transporte'),
  patterns('Patterns'),
  view('Janelas'),
  playlist('Playlist'),
  pianoRoll('Piano Roll'),
  channelRack('Channel Rack'),
  mixer('Mixer');

  const ShortcutSection(this.label);
  final String label;
}

class AppShortcut {
  const AppShortcut(this.id, this.section, this.label, this.keys);
  final String id, label;
  final ShortcutSection section;
  final SingleActivator keys;
}

typedef _K = LogicalKeyboardKey;
typedef _S = ShortcutSection;

/// Every shortcut of the app: the shell binds the general ones from here, the
/// menus show them and Ajuda lists them all. Those of a window are handled by
/// it (a test presses each one).
const kShortcuts = <AppShortcut>[
  AppShortcut('new', _S.file, 'Novo', SingleActivator(_K.keyN, control: true)),
  AppShortcut('open', _S.file, 'Abrir…', SingleActivator(_K.keyO, control: true)),
  AppShortcut('save', _S.file, 'Salvar', SingleActivator(_K.keyS, control: true)),
  AppShortcut('saveAs', _S.file, 'Salvar como…', SingleActivator(_K.keyS, control: true, shift: true)),
  AppShortcut('import', _S.file, 'Importar áudio…', SingleActivator(_K.keyI, control: true)),
  AppShortcut('export', _S.file, 'Exportar…', SingleActivator(_K.keyR, control: true)),
  AppShortcut('undo', _S.edit, 'Desfazer', SingleActivator(_K.keyZ, control: true)),
  AppShortcut('redo', _S.edit, 'Refazer', SingleActivator(_K.keyY, control: true)),
  AppShortcut('cut', _S.edit, 'Recortar', SingleActivator(_K.keyX, control: true)),
  AppShortcut('copy', _S.edit, 'Copiar', SingleActivator(_K.keyC, control: true)),
  AppShortcut('paste', _S.edit, 'Colar', SingleActivator(_K.keyV, control: true)),
  AppShortcut('duplicate', _S.edit, 'Duplicar', SingleActivator(_K.keyB, control: true)),
  AppShortcut('delete', _S.edit, 'Apagar', SingleActivator(_K.delete)),
  AppShortcut('selectAll', _S.edit, 'Selecionar tudo', SingleActivator(_K.keyA, control: true)),
  AppShortcut('play', _S.transport, 'Tocar / parar', SingleActivator(_K.space)),
  AppShortcut('pause', _S.transport, 'Pausar', SingleActivator(_K.space, control: true)),
  AppShortcut('song', _S.transport, 'Alternar PAT / SONG', SingleActivator(_K.keyL)),
  AppShortcut('record', _S.transport, 'Gravar', SingleActivator(_K.keyR)),
  AppShortcut('waitNote', _S.transport, 'Esperar tocar para gravar', SingleActivator(_K.keyI, control: true, shift: true)),
  AppShortcut('typing', _S.transport, 'Teclado do PC como piano', SingleActivator(_K.keyT, control: true)),
  AppShortcut('linkSeveral', _S.transport, 'Vincular vários controladores', SingleActivator(_K.keyJ, control: true)),
  AppShortcut('nextPattern', _S.patterns, 'Próximo pattern vazio', SingleActivator(_K.f4)),
  AppShortcut('renamePattern', _S.patterns, 'Renomear pattern', SingleActivator(_K.f2)),
  AppShortcut('playlist', _S.view, 'Playlist', SingleActivator(_K.f5)),
  AppShortcut('channelRack', _S.view, 'Channel Rack', SingleActivator(_K.f6)),
  AppShortcut('pianoRoll', _S.view, 'Piano Roll', SingleActivator(_K.f7)),
  AppShortcut('picker', _S.view, 'Plugin Picker', SingleActivator(_K.f8)),
  AppShortcut('browser', _S.view, 'Browser', SingleActivator(_K.f8, alt: true)),
  AppShortcut('mixer', _S.view, 'Mixer', SingleActivator(_K.f9)),
  AppShortcut('settings', _S.view, 'Configurações', SingleActivator(_K.f10)),
  AppShortcut('projectSettings', _S.view, 'Configurações do projeto', SingleActivator(_K.f11)),
  AppShortcut('clock', _S.view, 'Relógio grande', SingleActivator(_K.f5, alt: true)),
  AppShortcut('performance', _S.view, 'Monitor de desempenho', SingleActivator(_K.f6, alt: true)),
  AppShortcut('scenes', _S.view, 'Cenas', SingleActivator(_K.f7, alt: true)),
  AppShortcut('closeAll', _S.view, 'Fechar todas as janelas', SingleActivator(_K.f12)),
  AppShortcut('plDraw', _S.playlist, 'Lápis', SingleActivator(_K.keyP)),
  AppShortcut('plPaint', _S.playlist, 'Pincel', SingleActivator(_K.keyB)),
  AppShortcut('plDelete', _S.playlist, 'Apagar (ferramenta)', SingleActivator(_K.keyD)),
  AppShortcut('plMute', _S.playlist, 'Mudo', SingleActivator(_K.keyT)),
  AppShortcut('plSlice', _S.playlist, 'Cortar', SingleActivator(_K.keyC)),
  AppShortcut('plSelect', _S.playlist, 'Selecionar', SingleActivator(_K.keyE)),
  AppShortcut('plSlip', _S.playlist, 'Deslizar o conteúdo', SingleActivator(_K.keyS)),
  AppShortcut('plMarker', _S.playlist, 'Marcador na posição atual', SingleActivator(_K.keyT, alt: true)),
  AppShortcut('plGroup', _S.playlist, 'Agrupar pistas', SingleActivator(_K.keyG, shift: true)),
  AppShortcut('plInsertTime', _S.playlist, 'Inserir tempo no trecho da régua', SingleActivator(_K.insert, control: true)),
  AppShortcut('plRemoveTime', _S.playlist, 'Remover o trecho da régua', SingleActivator(_K.delete, control: true)),
  AppShortcut('prDraw', _S.pianoRoll, 'Lápis', SingleActivator(_K.keyP)),
  AppShortcut('prPaint', _S.pianoRoll, 'Pincel', SingleActivator(_K.keyB)),
  AppShortcut('prDelete', _S.pianoRoll, 'Apagar (ferramenta)', SingleActivator(_K.keyD)),
  AppShortcut('prMute', _S.pianoRoll, 'Mudo', SingleActivator(_K.keyT)),
  AppShortcut('prSlice', _S.pianoRoll, 'Cortar', SingleActivator(_K.keyC)),
  AppShortcut('prSelect', _S.pianoRoll, 'Selecionar', SingleActivator(_K.keyE)),
  AppShortcut('prSlide', _S.pianoRoll, 'Slide nas notas novas', SingleActivator(_K.keyS)),
  AppShortcut('prPorta', _S.pianoRoll, 'Porta nas notas novas', SingleActivator(_K.keyO)),
  AppShortcut('prStepEdit', _S.pianoRoll, 'Passo a passo', SingleActivator(_K.keyE, control: true)),
  AppShortcut('prUp', _S.pianoRoll, 'Subir um semitom', SingleActivator(_K.arrowUp)),
  AppShortcut('prDown', _S.pianoRoll, 'Descer um semitom', SingleActivator(_K.arrowDown)),
  AppShortcut('prOctaveUp', _S.pianoRoll, 'Subir uma oitava', SingleActivator(_K.arrowUp, control: true)),
  AppShortcut('prOctaveDown', _S.pianoRoll, 'Descer uma oitava', SingleActivator(_K.arrowDown, control: true)),
  AppShortcut('prGhosts', _S.pianoRoll, 'Notas dos outros canais', SingleActivator(_K.keyV, alt: true)),
  AppShortcut('prQuickQuantize', _S.pianoRoll, 'Quantizar rápido', SingleActivator(_K.keyQ, control: true)),
  AppShortcut('prQuickChop', _S.pianoRoll, 'Picotar rápido', SingleActivator(_K.keyU, control: true)),
  AppShortcut('prGlue', _S.pianoRoll, 'Juntar notas', SingleActivator(_K.keyG, control: true)),
  AppShortcut('prQuickLegato', _S.pianoRoll, 'Legato rápido', SingleActivator(_K.keyL, control: true)),
  AppShortcut('prQuantize', _S.pianoRoll, 'Quantizar…', SingleActivator(_K.keyQ, alt: true)),
  AppShortcut('prChop', _S.pianoRoll, 'Picotar…', SingleActivator(_K.keyU, alt: true)),
  AppShortcut('prArticulate', _S.pianoRoll, 'Articular…', SingleActivator(_K.keyL, alt: true)),
  AppShortcut('prStrum', _S.pianoRoll, 'Strum…', SingleActivator(_K.keyS, alt: true)),
  AppShortcut('prArpeggiate', _S.pianoRoll, 'Arpejar…', SingleActivator(_K.keyA, alt: true)),
  AppShortcut('prFlam', _S.pianoRoll, 'Flam…', SingleActivator(_K.keyF, alt: true)),
  AppShortcut('prClaw', _S.pianoRoll, 'Claw machine…', SingleActivator(_K.keyW, alt: true)),
  AppShortcut('prLimit', _S.pianoRoll, 'Limitar…', SingleActivator(_K.keyK, alt: true)),
  AppShortcut('prFlip', _S.pianoRoll, 'Inverter…', SingleActivator(_K.keyY, alt: true)),
  AppShortcut('prRandomize', _S.pianoRoll, 'Aleatorizar…', SingleActivator(_K.keyR, alt: true)),
  AppShortcut('prLevels', _S.pianoRoll, 'Escalar níveis…', SingleActivator(_K.keyX, alt: true)),
  AppShortcut('prLfo', _S.pianoRoll, 'LFO…', SingleActivator(_K.keyO, alt: true)),
  AppShortcut('rackGraph', _S.channelRack, 'Graph Editor', SingleActivator(_K.keyK, control: true)),
  AppShortcut('rackClone', _S.channelRack, 'Clonar canais', SingleActivator(_K.keyC, alt: true)),
  AppShortcut('rackDelete', _S.channelRack, 'Apagar canais', SingleActivator(_K.delete, alt: true)),
  AppShortcut('rackGroup', _S.channelRack, 'Agrupar canais', SingleActivator(_K.keyG, alt: true)),
  AppShortcut('mxLook', _S.mixer, 'Nome, cor e ícone do insert', SingleActivator(_K.f2)),
  AppShortcut('mxRoute', _S.mixer, 'Enviar o canal ao insert', SingleActivator(_K.keyL, control: true)),
  AppShortcut('mxRouteMany', _S.mixer, 'Enviar vários canais em sequência', SingleActivator(_K.keyL, control: true, shift: true)),
  AppShortcut('mxLeft', _S.mixer, 'Mover o insert para a esquerda', SingleActivator(_K.arrowLeft, alt: true)),
  AppShortcut('mxRight', _S.mixer, 'Mover o insert para a direita', SingleActivator(_K.arrowRight, alt: true)),
  AppShortcut('mxWave', _S.mixer, 'Medidores em forma de onda', SingleActivator(_K.keyW, alt: true)),
];

final _byId = {for (final s in kShortcuts) s.id: s.keys};

SingleActivator shortcutOf(String id) => _byId[id]!;

/// `Ctrl+Shift+S`.
String shortcutText(SingleActivator a) => [
      if (a.control) 'Ctrl',
      if (a.alt) 'Alt',
      if (a.shift) 'Shift',
      switch (a.trigger) {
        _K.space => 'Espaço',
        _K.delete => 'Del',
        _K.insert => 'Ins',
        _K.arrowUp => '↑',
        _K.arrowDown => '↓',
        _K.arrowLeft => '←',
        _K.arrowRight => '→',
        final k => k.keyLabel,
      },
    ].join('+');
