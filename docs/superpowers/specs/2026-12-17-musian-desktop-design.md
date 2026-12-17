# Design — Musian para Windows (desktop)

> Substitui o design mobile (`2026-12-17-nitrous-daw-design.md`) como direção atual. O app Android fica para um projeto posterior. Mockups aprovados: `.superpowers/brainstorm/1728-1797545206/content/musian-v4.html`. Pesquisa de estética: `reports/Estética visual do Musian.md`.

## 1. Intenção

Um DAW pessoal (só o dono usa, não é para venda) para fazer beats no PC: colocar samples, montar drums e 808 no step sequencer e no piano roll, editar áudio, gravar voz e chegar à música pronta.

A UI e a UX devem ser **quase idênticas às do FL Studio**: quem já usa FL abre o Musian e se vira sem aprender nada. Muda só a "pele": o visual mistura a estética dos álbuns *Nitrous* e *Octane* de Don Toliver, o plástico roxo translúcido (Orchid, N64, Game Boy, Xbox 360 transparente) e o Liquid Glass da Apple, com a fluidez de animação da Apple.

## 2. Objetivos, não-objetivos e anti-objetivos

**Objetivos**
- Layout e comportamento do FL Studio: menu e toolbar com transporte no topo, Browser à esquerda, Playlist ao fundo, janelas flutuantes dentro do app (Channel Rack, Piano Roll, Mixer, plugins), modos PAT/SONG, patterns, atalhos de teclado do FL (F5 Playlist, F6 Channel Rack, F7 Piano Roll, F9 Mixer, Espaço play/stop, etc.).
- Qualidade de áudio máxima: motor C++ com somatório em double, resampling de alta qualidade, baixa latência.
- Arquivo de projeto próprio que abre **idêntico** em outro PC: tracks, patterns, notas do piano roll, samples embutidos, ajustes de mixer, EQ e synth.
- Ferramentas da v1 completas para o fluxo beat → voz: sampler, step sequencer, piano roll, synth nativo, mixer com EQ, metrônomo, BPM, gravação de áudio.

**Não-objetivos (por agora)**
- Android/mobile (projeto posterior; o motor C++ continua portátil).
- macOS e Linux.
- Hospedar VST3 de terceiros: vem depois, mas a arquitetura deve deixar espaço para isso.
- ASIO: vem depois do WASAPI.

**Anti-objetivos**
- Usar o "N" do *Nitrous* ou qualquer logo ou marca de Porsche, Atlantic, Image-Line ("Fruity").
- Vidro sobre vidro ou vidro no conteúdo que atrapalhe a leitura de notas e ondas.
- Glitches ou estalos no áudio por causa da UI: a UI nunca bloqueia o motor.

## 3. Abordagens consideradas

| | Abordagem | Troca |
|---|---|---|
| **A (escolhida)** | Flutter desktop (Windows) para a UI + o motor C++20 que já existe (plano 01), com saída WASAPI agora e ASIO e VST3 depois | Reaproveita o motor testado (48 testes) e o app Flutter. O Flutter desenha o vidro, as molas e as janelas internas com liberdade total. Hospedar VST3 depois exige janela nativa filha, o que é factível. |
| B | JUCE (C++) para tudo | Padrão da indústria, ASIO e VST3 prontos. Mas a UI customizada (vidro, molas) é bem mais trabalhosa, e o app Flutter existente seria jogado fora. |
| C | Electron/web + motor nativo | UI fácil de estilizar, mas pesada, e o caminho até o áudio é mais longo. |

O usuário delegou a escolha ("o melhor para fidelidade de áudio"). A **A** mantém a qualidade, porque todo o áudio fica em C++ fora da UI, e aproveita o que já foi feito.

## 4. Arquitetura técnica

- **Motor (`engine/`, C++20)** continua o dono de todo o áudio. O que entra:
  - **WasapiDevice** (Windows, modo shared por padrão e exclusive opcional), implementando a interface `AudioDevice` que já existe, ao lado do OboeDevice.
  - **Modelo de projeto no motor:** canais (sampler, synth), patterns (steps + notas), clips de pattern e de áudio na playlist, mixer (inserts, volume, pan, envio para master), automação básica fica para depois.
  - **Sequenciador** com resolução de tick em PPQ 96 (como o FL), patterns tocados no modo PAT ou na Playlist no modo SONG, swing global.
  - **Instrumentos nativos:** Sampler (um sample por canal, com pitch, ADSR e corte) e um synth subtrativo simples (2 osciladores, filtro, ADSR, LFO).
  - **Efeitos nativos:** EQ paramétrico de 7 bandas (no estilo do "Parametric EQ 2"), compressor, reverb, delay, limiter no master.
  - **Metrônomo**, BPM, loop, **gravação de entrada** (voz) em WAV 32-bit float.
  - **Export** para WAV (16/24/32f) e MP3 depois.
  - Continua a API C pura (`musian_engine.h`) chamada por `dart:ffi`, com snapshots imutáveis enviados ao thread de áudio por filas lock-free, como no plano 01.
- **App (`app/`, Flutter desktop Windows):** Riverpod para estado, um "window manager" próprio para as janelas internas (arrastar, redimensionar, trazer para frente, maximizar e minimizar dentro do app, lembrar posição no projeto).
- **Desempenho:** 60 fps mínimo com playlist cheia. O vidro (BackdropFilter) aparece só no cromo, e a placa de circuito é desenhada uma vez em cache (sem custo por frame).

## 5. Formato do projeto `.musian`

- Arquivo único **ZIP** com `project.json` (versão do formato, BPM, canais, patterns, notas, playlist, mixer, parâmetros de plugins e posições das janelas) e uma pasta `samples/` com **cópias** de todos os áudios usados (com hash para não duplicar).
- Abrir em outro PC reproduz tudo igual, sem depender de caminhos locais.
- O campo `formatVersion` permite migrar arquivos antigos. Salvar escreve em arquivo temporário e renomeia, para nunca corromper o projeto se faltar luz. Autosave periódico.

## 6. Design visual

### Temas: **Lab White** e **Smoke** (nomes obrigatórios, definidos pelo usuário)
Os dois existem no app e são trocáveis nas opções:
- **Lab White:** base branca de laboratório (#F4F4F6), conteúdo claro, inspirado no *Nitrous*.
- **Smoke:** base escura (#16161C / #2A2A30), como o FL e o N64 Smoke Black, com conteúdo em tons neon suaves.

### Regras comuns (aprovadas nos mockups v2–v4)
- **Plástico roxo translúcido só no cromo:** barra de menu, toolbar e transporte, barras de título das janelas flutuantes. Roxo profundo e saturado (gradiente ≈ `rgba(105,25,215,.58)` → `rgba(52,0,125,.74)`), pouco blur, saturação alta, reflexo no topo, borda interna escura (espessura) e brilho na aresta.
- **Placa de circuito por trás do plástico:** gerada proceduralmente (trilhas em 0/45/90°, vias, chips com pinos), **nunca repete como azulejo**, com semente diferente por tema e opcionalmente por projeto.
- **Conteúdo opaco** (playlist, piano roll, channel rack, mixer, browser), seguindo a regra do Liquid Glass: vidro só na navegação, sem vidro sobre vidro.
- **Formas de onda iguais às do FL:** espelhadas em cima e embaixo do eixo, pico e RMS, altura proporcional ao volume (partes fortes sobem, graves ficam baixos e densos). Usam `musian_clip_peaks`.
- **Knobs:** **círculos chapados vistos de cima** (sem lateral cilíndrica), gradiente radial com reflexo, indicador escuro e sombra leve. Cores: **amarelo, laranja, roxo translúcido e branco**. Na toolbar ficam três knobs com rótulo: **VOL** (amarelo, volume master), **PITCH** (roxo, afinação master) e **SWING** (laranja, swing global).
- **Gravar** em laranja (#F26A1B). Play é um botão branco com o ícone roxo.
- **Visor de tempo e BPM** com fonte mono e brilho de fósforo CRT (#C9B6FF) sobre fundo quase preto.
- **Steps ativos** em roxo com brilho. Notas do piano roll em roxo.
- **Cores de clip:** lilás, azul gelo, pêssego e verde, em tons suaves por tema.
- **Tipografia:** Segoe UI Variable na UI e uma mono (JetBrains Mono, embutida no app) para números.
- **Movimento:** molas no estilo Apple (bounce 0–0,15, 0,3–0,5 s) ao abrir e fechar janelas, menus e pills. Reduzir movimento e transparência quando o Windows pedir. Slider "intensidade do vidro" nas opções.

## 7. Ordem de construção sugerida

1. WasapiDevice + app Flutter rodando no Windows com o motor atual (tocar um WAV).
2. Shell visual: temas Lab White e Smoke, cromo de vidro, placa procedural, knobs, window manager.
3. Playlist com clips de áudio, formas de onda e transporte (BPM, metrônomo, loop).
4. Channel Rack + step sequencer + Sampler + patterns (modo PAT/SONG).
5. Piano Roll + synth nativo.
6. Mixer + EQ e efeitos nativos.
7. Gravação de voz.
8. Formato `.musian` (salvar e abrir) + export WAV.
9. Depois: ASIO, VST3, automação, MP3.

Cada etapa vira um plano de implementação próprio.

## 8. Restrições

- Windows 10/11 x64. Toolchain: Flutter 3.50 (Windows desktop) e CMake + clang/MSVC para o motor.
- Áudio interno em 32-bit float, mix em double, 44,1 ou 48 kHz conforme o dispositivo.
- Nada de chamada bloqueante, alocação ou lock no thread de áudio.
- Repositório `ianeusantiago/musian`. Commit e push só quando o dono pedir.

## 9. Decisões do construtor (marcadas como escolha minha)

- **Dono do modelo:** o Dart é dono do projeto (fonte da verdade, undo/redo e serialização). A cada edição, o Dart compila um snapshot imutável do que toca e envia ao motor pela API C (granularidade: por pattern, por clip e por canal; não o projeto inteiro). O motor só toca. Isso estende o padrão do plano 01.
- **Undo/redo na v1:** sim, pilha de comandos no Dart (Ctrl+Z / Ctrl+Y como no FL).
- **Código existente:** o motor (Transport, Timeline, loader, resampler, SPSC, API C, `musian_clip_peaks`) é reaproveitado. A UI mobile do app é **reescrita**; ficam os bindings FFI, `EngineApi`, `LoadGate` e o Riverpod.
- **Escopo FL da v1:** Channel Rack com steps, swing e pitch por canal; Piano Roll com desenhar, apagar, selecionar, mover, redimensionar, quantizar, snap, velocity, ghost notes e destaque de escala; Playlist com mover, cortar (slice), duplicar, mutar e redimensionar clips; Browser de pastas com preview. Stamp, slip-edit e chops ficam para depois.
- **Gravação:** WASAPI shared por padrão (meta ≤ 20 ms de ida e volta) e exclusive opcional (meta ≤ 10 ms); compensação de latência automática pela latência reportada pelo dispositivo, com ajuste manual; monitoramento com o efeito do canal.
- **Sample rate:** o projeto guarda a taxa; samples são reamostrados para a taxa do dispositivo **na importação** (r8brain), mantendo o original no `.musian`. Troca de dispositivo reabre o stream e reamostra em segundo plano.
- **Plugins futuros:** cada plugin no `project.json` tem `type`, `version` e `state`. Para VST3, o `state` é um blob opaco em base64. Tipos desconhecidos são preservados intactos ao salvar.
- **"Idêntico":** o render offline do mesmo projeto em duas máquinas tem diferença ≤ −120 dBFS. Há testes golden de render no CI do motor. 60 fps são medidos com o overlay de performance do Flutter num projeto de referência (16 canais, 8 tracks de áudio).
- **Flutter:** a versão instalada é 3.50.3 (stable atual neste PC). Janela de VST3 nativa fica como janela filha Win32 posicionada sobre a janela interna; a viabilidade é verificada no plano de VST3.

## 10. Ajuste automático ao BPM (decisão do usuário)

- Na v1, samples e loops de áudio se esticam sozinhos para o BPM do projeto, como o stretch do FL, **ligado por padrão**.
- Existe uma opção nas Configurações ("Ajustar samples ao BPM do projeto") para desligar. Desligada, o sample toca no tempo original.
- O BPM original é detectado na importação (com ajuste manual por clip). O stretch preserva o tom (time-stretch de alta qualidade no motor, fora do thread de áudio quando possível).

## 11. Referência de funcionalidades do FL Studio

`docs/reference/FL_Studio_2026_guia_completo.md` (enviado pelo usuário) é a lista de referência do que o Musian deve ter: Channel Rack, Piano Roll, Playlist, Mixer, Sampler, envelopes, LFO, automação, gravação, edição de áudio, instrumentos e efeitos nativos, plugins, configurações e exportação. Cada plano futuro escolhe uma fatia desse guia e a implementa seguindo este design visual. Nada de um plano gigante: as funcionalidades entram aos poucos, plano por plano, sem usar nomes de marca da Image-Line ("Fruity"), da Xfer ou da Roland.

## 12. Deixado para o construtor

- Detalhes internos do window manager e do layout das janelas.
- Algoritmos de DSP (filtros, reverb) desde que soem limpos e sem aliasing audível.
- Estrutura interna exata do `project.json`, desde que seja versionada e completa.
