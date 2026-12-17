# Design — Musian (app de produção musical)

Data: 2026-12-17 · Nome: **Musian** · Código publicado no GitHub, repositório "Musian" (já criado pelo usuário). Android 10+ confirmado.

## 1. Intenção
Um estúdio de música pessoal (uso próprio, sem venda), primeiro no Android e depois no PC (Windows). Ele junta:
- o **poder técnico do FL Studio**: sequenciador de passos, piano roll, sampler, muitos plugins;
- a **organização do GarageBand**: faixas coloridas numa linha do tempo, teclado virtual, biblioteca lateral;
- a **estética do álbum *Nitrous*** do Don Toliver.

O objetivo é fazer uma música inteira no celular com qualidade profissional e compartilhar o projeto com amigos exatamente como foi feito.

## 2. Fluxo principal (o que a v1 precisa fazer muito bem)
1. **Importar samples**: WAV, MP3, FLAC, AIFF, M4A como faixa de áudio.
2. **Editar o sample**: cortar, mover, fade, inverter, ganho, mudar tom e velocidade de forma independente (time-stretch e pitch-shift), fatiar em pedaços (chop) por transiente ou em grade, e mandar as fatias para os pads.
3. **Drums e grave**:
   - pads 4×4 com sons carregáveis;
   - sequenciador de passos estilo FL (16/32 passos, swing, velocidade por passo);
   - instrumento 808/baixo com glide e piano roll.
4. **Gravar voz**: microfone com monitoramento de baixa latência, várias tomadas (takes), punch-in, efeitos na voz.
5. **Mixar e exportar**: mixer com volume, pan, mute, solo, envio para reverb/delay. Exporta para WAV (24-bit/32-bit float) e MP3.
6. **Salvar e compartilhar o projeto** (seção 6).

## 3. Objetivos, não-objetivos e anti-objetivos
**Objetivos v1:** o fluxo da seção 2 completo, estável e sem atraso perceptível; visual *Nitrous*; arquivo de projeto portátil.

**Fora da v1 (vem depois):**
- versão PC;
- plugins VST/AU de terceiros;
- controladores MIDI USB (planejado para a v1.1, porque a arquitetura já prevê);
- sintetizadores avançados;
- automação completa;
- colaboração em tempo real.

**Anti-objetivos (falha mesmo que funcione):**
- áudio com estalos, atraso na gravação ou qualidade degradada ao esticar o sample;
- interface poluída ou "cara de FL Studio";
- copiar o visual do GarageBand ou da Apple: usamos a organização, não a identidade deles;
- projeto que abre diferente no celular do amigo.

## 4. Abordagens consideradas
| Abordagem | Vantagem | Custo |
|---|---|---|
| **A. Flutter (tela) + motor C++ com Oboe (escolhida)** | Interface fluida e bonita, áudio nativo de baixa latência, mesmo código vai para o PC | Duas camadas, com ponte FFI entre elas |
| B. JUCE puro | Padrão da indústria de plugins | Interface no nível "Apple" é cara e fica menos fluida no celular |
| C. Web/PWA | Começa rápido | Latência alta no Android, o que inviabiliza gravar voz |

O usuário deixou a escolha comigo, pedindo a melhor fidelidade de áudio possível. Escolhi A, com o motor focado em qualidade.

## 5. Arquitetura técnica (minhas escolhas)
**Interface: Flutter (Dart)**
- Renderização própria (Impeller), animações a 120 Hz.
- A tela nunca toca no áudio: ela só envia comandos e lê o estado.

**Motor de áudio: C++20, sem dependência de UI**
- **Saída e entrada:** Oboe (AAudio) em modo *LowLatency + Exclusive*. No PC o mesmo motor usa WASAPI/ASIO via miniaudio ou RtAudio.
- **Qualidade de áudio:**
  - processamento interno em **32-bit float**, soma do mix em **64-bit double**;
  - taxa de 48 kHz no projeto (padrão), com 44.1/96 kHz opcionais;
  - samples de outras taxas convertidos com resampler de alta qualidade (**r8brain-free**, MIT);
  - time-stretch e pitch-shift com **Rubber Band Library** (motor R3, o de mais alta qualidade). É GPL, o que é aceitável porque o app é de uso pessoal. Alternativa caso um dia vire produto: Signalsmith Stretch (MIT);
  - **oversampling** 2–4× em saturação e distorção, para evitar aliasing;
  - **dither** na exportação para 16/24-bit;
  - nada de alocação de memória ou lock na thread de áudio: comunicação por filas lock-free.
- **Decodificação:** dr_wav, dr_flac e minimp3 (domínio público/MIT). M4A pelo MediaCodec do Android.

**Ponte:** `dart:ffi` para uma API C fina, e filas lock-free para comandos e medidores.

**Plugins nativos da v1** (todos no motor, com parâmetros salvos no projeto):
- EQ paramétrico de 8 bandas;
- compressor (com sidechain);
- reverb (algorítmico, estilo plate/hall);
- delay (sincronizado ao BPM, ping-pong);
- saturação/distorção;
- filtro (LP/HP/BP com ressonância);
- chorus;
- limiter no master;
- afinador de voz (pitch-correct estilo "auto-tune", com escala e velocidade).

Com essa arquitetura, cada plugin é um módulo e a lista cresce sem mexer no resto.

**Instrumentos da v1:**
- Sampler: pads, fatias, multi-sample básico;
- Drum machine: pads + sequenciador;
- 808/Bass: oscilador + sample, glide, saturação;
- Teclado virtual na tela, com escala/acorde para facilitar.

**Biblioteca inicial:** kits de bateria, 808s e one-shots de bancos livres (CC0), embutidos no app. Fica fácil importar pastas próprias.

## 6. Formato do projeto (compartilhável)
- Arquivo único **`.nproj`**: um ZIP contendo:
  - `project.json`: faixas, clipes, padrões, notas, mixer, plugins com todos os parâmetros, BPM, tom, compasso, versão do formato;
  - `audio/`: todos os samples e gravações usados, em FLAC sem perda;
  - `presets/`: presets usados.
- Abrir o arquivo no celular de outra pessoa reproduz tudo exatamente igual. Nenhuma dependência externa, porque os samples vão dentro.
- Campo `formatVersion` com migração, para projetos antigos abrirem em versões novas do app e no PC.
- Compartilhar pelo menu nativo do Android (WhatsApp, Drive etc.) e abrir o `.nproj` direto no app.

## 7. Design visual — estética *Nitrous*
Pesquisa:
- campanha em branco quase total, preto e branco de alto contraste, carro de Le Mans e macacão de piloto;
- "N" gigante como marca;
- teasers num laboratório branco ("cientista maluco"), filmados em Stuttgart;
- o synth Orchid: Nitrous em **roxo translúcido Pantone 266C**, inspirado no Game Boy transparente;
- direção da agência Love and Money: datamosh e tipografia brilhante de CRT.

Tradução para o app:
- **Base:** branco frio e cinzas muito claros ("laboratório"), preto para o texto, muito espaço vazio, cantos suaves, sombras quase invisíveis.
- **Cor viva:** roxo translúcido (~#6B2BD9 com brilho e transparência) só no que está "vivo": pads acesos, gravando, playhead, seleção.
- **Faixas:** coloridas como no GarageBand, mas em tons dessaturados e pastel sobre o branco.
- **Detalhes CRT/glitch:** visor de BPM/tempo, medidores e telas de carregamento. Usados com moderação.
- **Marca:** um "N" geométrico grande na tela inicial e no ícone.
- **Tipografia:** sans geométrica limpa (Inter ou similar) e monoespaçada para números do visor.
- **Modo escuro** opcional, derivado da imagem do teclado roxo em ambiente escuro.

Telas principais da v1:
- **Início:** projetos recentes, "N" grande, novo projeto.
- **Linha do tempo:** faixas à esquerda, clipes, transporte no topo. É o layout do GarageBand, adaptado para celular na horizontal.
- **Editor de sample:** forma de onda, chop, tom e velocidade.
- **Pads + sequenciador:** grade 4×4 com brilho roxo e passos abaixo.
- **Piano roll + teclado.**
- **Mixer + rack de plugins.**
- **Biblioteca lateral** de sons.

Os mockups visuais serão apresentados para aprovação antes da implementação das telas.

## 8. Restrições
- Android 10+ (API 29+). Alvo de latência ida-e-volta abaixo de 20 ms em aparelhos compatíveis com AAudio "pro audio". O app mede a latência e compensa a gravação automaticamente.
- Funciona 100% offline, sem conta e sem servidor.
- Uso pessoal: licenças GPL permitidas.

## 9. Ordem de construção sugerida
1. Motor de áudio + reprodução de faixas de áudio + transporte (play/stop/loop/BPM).
2. Importação e edição de samples (corte, stretch, pitch, chop).
3. Pads + sequenciador + 808/piano roll.
4. Gravação de voz com compensação de latência.
5. Mixer + plugins.
6. Formato `.nproj` + compartilhamento + exportação.
7. Polimento visual *Nitrous*.

## 10. Deixado para o construtor
- Estrutura interna de pastas e nomes; gerenciamento de estado no Flutter (Riverpod sugerido).
- Algoritmos específicos dos efeitos, desde que atinjam a qualidade descrita.
- Escolha exata dos bancos de som CC0.

## 11. Ideias complementares (para depois)
- Controladores MIDI USB e Bluetooth (como os das referências).
- Separação de stems com IA (voz/bateria/baixo de um sample).
- Detecção automática de BPM e tom do sample.
- Gravar "ideia rápida": abrir o app e gravar um loop em 1 toque.
- Modo performance estilo Launchpad (clipes disparados ao vivo).
- Versão PC com suporte a plugins VST3.
