# FL Studio 2026: guia completo de funcionalidades

Referência para usar em outro projeto. Pesquisa feita em 17/12/2026.

**Como ler as marcações**

| Marca | Significado |
|---|---|
| ✅ | Conferido em fonte nesta pesquisa (principalmente o manual oficial) |
| 📚 | Conhecimento geral sobre o FL Studio, **não reconferido** agora. Confira antes de tratar como especificação |
| 🛠️ | Sugestão minha para implementar no seu projeto. Não é como o FL faz por dentro |

Uma marca no título vale para a seção inteira, salvo indicação contrária. Nenhum guia cobre literalmente todo botão do FL: são centenas de plugins e menus. A seção 27 lista o que ficou raso.

## Índice

1. Versão e edições
2. Como o FL Studio funciona
3. Os seus 4 prints, item por item
4. Controles universais (knobs, sliders, LEDs)
5. Barra superior e menus
6. Browser e Plugin Picker
7. Channel Rack e step sequencer
8. Piano Roll
9. Playlist
10. Mixer
11. Configurações do canal e Sampler
12. Envelopes, LFO e filtro
13. Automação e curvas
14. Gravação
15. Edição de áudio
16. Fundamentos de síntese
17. Instrumentos nativos
18. Serum 2 e ZENOLOGY
19. Efeitos
20. Plugins: como adicionar, Wrapper e Patcher
21. Visualizadores, controladores, FL Cloud e Gopher
22. Configurações do programa
23. Arquivos e exportação
24. Atalhos
25. Passo a passo: do zero a um beat
26. Guia de implementação para o seu projeto
27. Lacunas e fontes

---

## 1. Versão e edições ✅

- A versão mais nova encontrada é a **FL Studio 2026.2.1**, de 8/12/2026. Ou seja, é o "FL 26".
- A 2026.1 saiu em julho de 2026; a 2026.2, em 1º/12/2026.
- As atualizações são vitalícias e gratuitas para quem tem licença.

### 1.1 Novidades da linha 2026

| Novidade | O que faz |
|---|---|
| FLEX reconstruído | Novo motor, novo navegador de presets, menos CPU |
| Transmitter | Separa o som em transiente (ataque) e sustain (corpo) para processar cada um |
| Chord Progression Tool | Gera e edita progressões de acordes no Piano Roll |
| Chord Stamp melhorado | Botão direito cria acordes a partir de uma seleção |
| Audio Logger | Grava o tempo todo o que passa no Master, para recuperar ideias |
| Remix a Song | Carrega uma música, detecta o tempo e separa em stems |
| Gopher | Assistente de IA que responde dúvidas e executa ações no projeto |
| Backup na FL Cloud | Salva cópias dos projetos na nuvem |
| Stems com 6 faixas (26.2) | Adiciona Guitarra e Piano (All Plugins) |
| Nebula (26.2) | Mapa de pontos coloridos para escolher presets parecidos |
| PitchHiker (26.2) | Correção de afinação em tempo real (All Plugins) |
| Pressure (26.2) | Compressor estéreo (Producer ou superior) |
| 25 slots de efeito por faixa (26.2) | Antes eram 10 |
| Atalhos personalizáveis (26.2) | Toolbar, menu principal e Channel Rack |

### 1.2 Edições pagas

Existem quatro: **Fruity < Producer < Signature < All Plugins**.

| Recurso | Fruity | Producer | Signature | All Plugins |
|---|---|---|---|---|
| Piano Roll, Mixer, arranjo, automação, VST/AU/CLAP, MIDI | Sim | Sim | Sim | Sim |
| Gopher, gerador de acordes, Loop Starter | Sim | Sim | Sim | Sim |
| Audio Clips | até 8 | ilimitados | ilimitados | ilimitados |
| Gravação de áudio, Audio Logger, remoção de ruído | Não | Sim | Sim | Sim |
| Separação de stems | Não | 4 | 4 | 6 |
| Edison, Newtime | Não | Sim | Sim | Sim |
| NewTone | Não | Não | Sim | Sim |

**Plugins que dependem da edição**

| A partir de | Efeitos | Instrumentos |
|---|---|---|
| Producer | Pressure, Frequency Shifter, Hyper Chorus, Maximus, Multiband Delay, Pitcher, Spreader, Vocodex | Kepler, Slicex, SoundFont Player, Sytrus |
| Signature | Gross Beat, Hardcore, Low Lifter, Vintage Chorus, Vintage Phaser, Fruity Video Player | DirectWave completo, Harmless |
| All Plugins | Transmitter, PitchHiker, LuxeVerb, Pitch Shifter, Transient Processor, Emphasis, Transporter | Drumaxx, Harmor, Kepler Exo, Morphine, Ogun, PoiZone, Sakura, Sawer, Toxic Biohazard, Transistor Bass |

Os preços variam por país e promoção; consulte a loja da Image-Line.

---

## 2. Como o FL Studio funciona 📚

```
CHANNEL RACK            PATTERN                 PLAYLIST              MIXER              SAÍDA
(instrumentos e   ->    (um trecho com as  ->   (a música: blocos ->  (volume e     ->   (alto-falante
 samples)               notas de vários         no tempo)             efeitos)            ou arquivo)
                        canais)
        |_______________________ cada canal escolhe uma faixa do Mixer ___________________|
```

| Conceito | O que é |
|---|---|
| **Channel (canal)** | Uma fonte de som: um sample, um sintetizador, um clip de áudio ou de automação |
| **Plugin gerador** | Instrumento que cria som (Serum, 3x Osc) |
| **Plugin de efeito** | Processa um som que já existe (reverb, EQ) |
| **Pattern** | Um "bloco de ideia". Guarda notas e passos de um ou vários canais |
| **Clip** | Peça colocada na Playlist: de pattern, de áudio ou de automação |
| **Mixer track** | Caminho do áudio, com volume, pan, EQ e efeitos |
| **Master** | Faixa final, por onde tudo passa |

Três ideias que confundem iniciantes:

1. **Faixa da Playlist não é faixa do Mixer.** Qualquer clip pode ir em qualquer linha da Playlist. Quem decide o destino do som é o canal. ✅
2. **Editar um pattern altera todas as cópias dele** na música. Para variar uma só, use "Make unique".
3. **Modo PAT toca só o pattern atual; modo SONG toca a Playlist inteira.** ✅

---

## 3. Os seus 4 prints, item por item

Pelos prints aparecerem **10 slots de efeito**, a tela é de uma versão anterior à 26.2 (que passou a ter 25). As leituras abaixo são minha interpretação de imagens com baixa resolução.

### 3.1 Print 1: Mixer (layout "Wide alt")

| O que aparece | O que é |
|---|---|
| Coluna **M** | Master |
| Coluna **C** | Current: espelha a faixa selecionada, usada para medir ou gravar |
| **Insert 4 a 16** | Faixas comuns. A **Insert 12** está selecionada (contorno verde) |
| Barras verdes verticais | Medidores de pico (volume em tempo real) |
| Ponto verde sob o medidor | LED de mute da faixa |
| Knob redondo | Pan (esquerda/direita) |
| Controle deslizante | Volume da faixa (fader) |
| Ícones de setas perto do fader | Inversão de fase e troca de canais L/R |
| Knob azul na faixa 12 | Provavelmente separação estéreo |
| Ícone de relógio | Compensação de atraso (latência) da faixa |
| Bolinha embaixo | Armar para gravação |
| Triângulos e linhas na base | Roteamento: para onde a faixa envia o som |
| **Gross Beat** no painel direito | Efeito carregado num slot |
| Knob e LED ao lado do slot | Mistura (quanto do efeito) e liga/desliga |
| Gráfico com curva | EQ da própria faixa. A curva sobe e fica plana: indica corte nos graves |
| Sliders ao lado do gráfico | Ganho das bandas do EQ |
| **(none)** em cima e embaixo | Entrada de áudio e saída de áudio da faixa |

### 3.2 Print 2: Channel Rack

| Canal | Vai para | O que é |
|---|---|---|
| Fruit Kick | Master (`---`) | Sintetizador de bumbo (o que você chamou de "Fruitkey") |
| ZENOLOGY | Master (`---`) | Sintetizador da Roland (o "Genealogy") |
| Serum 2 | Master (`---`) | Sintetizador da Xfer |
| Serum 2 #2 | Mixer 10 | Segunda instância do Serum |
| 3x Osc | Mixer 11 | Sintetizador simples nativo |
| Serum 2 #3 | Mixer 12 (a do Gross Beat) | Terceira instância, selecionada |

- **Unsorted**: filtro de grupo de canais.
- Em cada linha, da esquerda para a direita: LED de mute, knob de pan, knob de volume, número da faixa do Mixer, botão do canal, luz de seleção. ✅
- À direita, os tracinhos verdes são a **prévia do Piano Roll**. Os quadradinhos vermelhos e cinza do kick são os **passos do step sequencer** (o "drumzinho").

### 3.3 Print 3: Sampler do canal "[808] Carti" + Fruity Soft Clipper

| Área | O que é |
|---|---|
| Abas do topo (onda, curva, chave) | Sample, Envelope/LFO e Miscellaneous |
| Sub-abas Panning, Volume, Mod X... | Qual parâmetro o envelope controla |
| Gráfico "Envelope" e LED laranja | Desenho do envelope e botão de ligar |
| DELAY, ATT, HOLD, DEC, SUS, REL | Estágios do envelope (seção 12) |
| TENSION | Curvatura de cada trecho |
| DELAY, ATT, AMT, SPEED, Tempo, Global | Controles do LFO |
| MOD Y + "Fast LP" | Ressonância e tipo do filtro |
| Root note C5, teclado | Nota em que o sample toca na afinação original |
| Enable main pitch / Add to key / Fine tune | Seguir o pitch global, somar ao tom, ajuste fino |
| **Soft Clipper**: THRES e POST | Limite onde começa a achatar os picos e volume de saída |

O "(Master)" no título mostra que o 808 está indo direto para o Master.

### 3.4 Print 4: barra superior

| Item | Função |
|---|---|
| Knob grande à esquerda | Volume de monitor (só o que você ouve) |
| Slider abaixo dele | Pitch geral |
| SONG | Modo música (alterna com PAT) |
| ▶ ■ ● | Tocar, parar, gravar |
| 147.000 | Tempo em BPM |
| Ícone de metrônomo | Clique de tempo |
| Ícone de espera | Só começa quando você tocar algo |
| 3.2. | Contagem antes de gravar |
| Ícones seguintes | Gravação que mistura notas e gravação em loop |
| 0:00:00 (M:S:CS) | Tempo: minutos, segundos, centésimos |
| Barra longa | Posição na música |
| Área escura | Osciloscópio / analisador / medidor |
| 5166 MB e números | Memória, CPU e polifonia |
| Ícones à direita | Histórico (desfazer), edição de áudio/corte, gravação por microfone, ajuda, salvar, exportar, informações, conta |
| Ícone de teclado (2ª linha) | Usar o teclado do computador como piano |
| Seta / curva / corrente | Entrada passo a passo, slide e link de controles (confirme passando o mouse) |
| (none) | Snap global |
| Pattern 1 | Seletor de pattern |
| Ícones de janelas | Playlist, Piano Roll, Channel Rack, Mixer, Browser e outros atalhos |
| "02/26 FLEX..." | Painel de notícias |

A **Hint Bar** (canto superior esquerdo) mostra o nome de qualquer coisa sob o mouse. É o jeito mais rápido de descobrir um ícone. ✅

---

## 4. Controles universais ✅

Todos os knobs e sliders do FL se comportam de forma parecida.

| Ação | Resultado |
|---|---|
| Clicar e arrastar para cima/baixo | Muda o valor (slider horizontal: esquerda/direita) |
| Ctrl + arrastar (ou os dois botões do mouse) | Ajuste fino |
| Shift + arrastar | Ignora as "paradas" em valores especiais |
| Alt + clique ou clique do meio | Volta ao padrão |
| Botão direito | Menu: digitar valor, controle ampliado, resetar, linkar a controlador |
| Botão direito > Create automation clip | Cria curva de automação (📚) |
| Botão direito > Edit events | Edita a automação dentro do pattern (📚) |
| Botão direito > Copy/Paste value | Copia o valor entre controles (📚) |

**LEDs**: clique liga/desliga. Em canais e faixas, o botão direito faz solo e Shift+clique trava o estado.

**Janelas**: o ícone no canto superior esquerdo abre o menu da janela. Janelas "grudam" entre si (Alt evita) e podem ser destacadas para outro monitor com "Detached".

**Presets de plugin**: setas no topo da janela do plugin avançam presets; botão direito abre a lista.

**Arrastar e soltar**: ondas de áudio e itens salváveis podem ser arrastados entre janelas e para o Browser.

---

## 5. Barra superior e menus

A barra pode ser reorganizada: botão direito numa área vazia > **Edit**. Ctrl+F11 esconde. ✅

### 5.1 Menus 📚

| Menu | Conteúdo principal |
|---|---|
| **File** | Novo, abrir, salvar, salvar nova versão, importar MIDI, exportar, templates, projetos recentes |
| **Edit** | Desfazer, refazer, cortar, copiar, colar, histórico |
| **Add** | Adicionar instrumento, efeito, canal de automação, plugins favoritos |
| **Patterns** | Criar, renomear, clonar, dividir por canal |
| **View** | Mostrar janelas, layouts, toolbar, plugin picker |
| **Options** | Audio, MIDI, General, File settings, Project, conta, gravação |
| **Tools** | Macros, gravadores (MIDI e Audio Logger), Chord Progression, Remix a Song, plugin manager |
| **Help** | Manual, tutoriais guiados, sobre, desbloqueio |

### 5.2 Transporte e tempo ✅

| Controle | Detalhes |
|---|---|
| Pat/Song | Atalho L |
| Play | Espaço toca e para; Ctrl+Espaço pausa |
| Stop | Duplo clique silencia todas as notas presas |
| Record | Botão direito escolhe o que gravar: automação, notas, áudio, clips |
| Tempo | De 10 a 522 BPM. Botão direito: Tap tempo, automação, empurrões, presets |
| Ajuste fino do tempo | Passos de 1/1000 BPM |
| Volume de monitor | Não sai no arquivo exportado |
| Pitch geral | Afeta instrumentos com "Enable main pitch"; permite definir a afinação do Lá (padrão 440 Hz) |

### 5.3 Snap global ✅

Define o "ímã" da grade: **Line, Cell, (none), 1/6 a 1 Step, 1/6 a 1 Beat, Bar**.
Equivalências: 1/4 step = semifusa (1/64); 1/4 beat = semicolcheia; 1/3 beat = tercina; 1 beat = semínima. Alt segurado desliga o snap temporariamente.

### 5.4 Painéis ✅

- **Time**: Bar:Beat:Tick ou Min:Seg:Centésimo.
- **Pattern**: seletor (até 999), renomear (F2), próximo vazio (F4), clonar, renderizar como áudio.
- **Output**: osciloscópio, espectro e medidor de pico (vermelho = clipando).
- **CPU/memória/polifonia**: perto de 100% de CPU o áudio falha. Duplo clique abre o monitor por plugin. O número de memória não é a RAM.
- **Chord panel**: identifica o acorde que está sendo tocado ou selecionado.
- **Online/News/Gopher**: notícias, downloads, ajuda e assistente (Alt+F1).

### 5.5 Botões de gravação ✅

| Botão | Atalho | Função |
|---|---|---|
| Metronome | Ctrl+M | Clique; o som pode ser trocado |
| Wait for input | Ctrl+I | Espera você tocar |
| Count-in | Ctrl+P | Contagem antes de gravar |
| Blend | - | Soma notas em vez de sobrescrever |
| Loop recording | - | Grava em ciclos |
| Step editing | Ctrl+E | Insere notas uma a uma |
| Typing keyboard to piano | Ctrl+T | Teclado do PC vira piano, com opção de escala |
| Multilink | Ctrl+J | Linka vários controles a um controlador físico de uma vez |

---

## 6. Browser e Plugin Picker 📚

O **Browser** (Alt+F8) é a coluna lateral com tudo que você pode arrastar:

- Packs de samples, loops e one-shots.
- Banco de plugins (instrumentos e efeitos) e presets.
- Projeto atual: patterns, plugins, histórico.
- Presets de Mixer e de Channel, projetos, gravações, backups.
- Aba de sons da FL Cloud, com "Find similar samples" ✅.

**Formas de usar**: clicar num sample para ouvir; arrastar para o Channel Rack (cria canal), para um canal existente (troca o som) ou para a Playlist (cria audio clip). Na 26.2, arquivos MIDI podem ser pré-ouvidos ✅.

Para incluir pastas próprias: Options > File settings > Browser extra search folders.

**Plugin Picker** (F8): grade visual de todos os plugins; dá para arrastar o ícone até o destino. **Plugin Manager** (Tools): escaneia VST/AU/CLAP e define favoritos.

---

## 7. Channel Rack e step sequencer ✅

Atalho F6.

### 7.1 Tipos de canal
Geradores (instrumentos), Sampler, Audio Clip, Automation Clip e Layer (um canal que dispara vários ao mesmo tempo 📚).

### 7.2 Controles de cada linha

| Controle | Comportamento |
|---|---|
| LED de mute | Clique muta; botão direito ou Ctrl+clique faz solo; Shift trava; Alt muta o grupo |
| Pan e volume | Enviados direto ao plugin. O Sampler começa em cerca de -5,2 dB (78%) |
| Número do Mixer | Arraste para escolher a faixa; `---` = Master |
| Botão do canal | Clique abre o plugin; Ctrl+clique pré-ouve; botão direito abre operações |
| Passos ou prévia | Step sequencer ou miniatura do Piano Roll |

### 7.3 Step sequencer (o "drumzinho")
- Cada quadrado é **uma semicolcheia** (1/16). O padrão são 16 passos (um compasso 4/4); o máximo é 512.
- Clique esquerdo ativa; direito apaga.
- Passos não têm duração (sem "note off"). Para cortar sons longos, use passo com velocity zero ou o Piano Roll.
- Os quadrados alternam de cor a cada 4 para marcar os tempos (📚).

**Exemplo de beat** 📚 (x = ligado, . = desligado):

```
              1 . . .  2 . . .  3 . . .  4 . . .
Kick        | x . . .  . . . .  . . x .  . . . . |
Clap/Snare  | . . . .  x . . .  . . . .  x . . . |
Hi-hat      | x . x .  x . x .  x . x .  x . x . |
```

### 7.4 Graph Editor (Ctrl+K)
Barras por passo, para dar vida ao ritmo: **Note, Velocity, Release, Fine Pitch (±100 cents), Mod X, Mod Y, Shift** (atraso), **Pan e Rep** (repetição, o "rolinho" de hi-hat). Arrastar com o botão direito faz rampa; Alt+clique reseta; Ctrl+arrastar escala as colunas.

### 7.5 Swing
Atrasa passos alternados para dar "balanço". O swing global (0 a 100%) multiplica o swing de cada canal; os dois precisam estar acima de zero.

### 7.6 Menu do canal
Piano roll, Graph editor, renomear/cor/ícone, carregar sample, **Cut self** (nova nota corta a anterior), inserir/substituir, Patcherize, clonar, apagar, preencher a cada 2/4/8 passos, preenchimento avançado, girar passos, receber notas de um controlador, criar instrumento DirectWave.

### 7.7 Menu do Channel Rack
Adicionar, **Loop Starter** (monta loops por gênero, com sorteio e envio para a Playlist), selecionar não usados, clonar (Alt+C), apagar (Alt+Del), mover, ordenar (cor, nome, faixa, tipo), agrupar (Alt+G), transpor, enviar a uma faixa livre do Mixer (Ctrl+L), declicking, loops independentes por canal.

---

## 8. Piano Roll

Atalho F7. É a grade onde o **eixo vertical é a nota** (teclado à esquerda) e o **horizontal é o tempo**. Cada retângulo é uma nota; o comprimento é a duração.

### 8.1 Ferramentas ✅

| Ferramenta | Tecla | Uso |
|---|---|---|
| Draw | P | Clique cria; arraste move; botão direito apaga |
| Paint | B | Pinta várias notas; Shift deixa monofônico |
| Drum paint | N | Liga e desliga passos como numa bateria eletrônica |
| Delete | D | Apaga clicando ou arrastando |
| Mute | T | Silencia notas sem apagar |
| Interpolate | I | Suaviza dados de automação em degraus |
| Slice | C | Corta notas com uma linha |
| Select | E | Seleciona; Shift soma ou retira |
| Zoom | Z | Aproxima uma área |
| Play selected | Y | Ouve e "esfrega" as notas |

### 8.2 Ações básicas 📚
- Esticar nota: arraste a borda direita.
- Ctrl+arrastar: seleção em caixa. Ctrl+A: tudo.
- Setas ↑/↓ movem um semitom; Ctrl+↑/↓ move uma oitava.
- Ctrl+B duplica; Ctrl+C/V copia e cola.

### 8.3 Painel de propriedades (parte de baixo) ✅
Barras verticais, uma por nota. O seletor escolhe o que mostrar: **velocity** (força), **pan**, **pitch fino**, **filter cutoff** ou **automação**.

- Shift+arrastar define um valor num intervalo; Alt+clique reseta; Alt+roda do mouse ajusta.
- Duplo clique na nota abre as propriedades: PAN, VEL, REL, MODX, MODY, slide, porta, grupo de cor, início e duração. REL só funciona em alguns plugins.

### 8.4 Slide e portamento ✅
- **Slide** (tecla S): uma nota-guia que **se sobrepõe** a outra faz o tom deslizar até ela. O tamanho da sobreposição define o tempo do deslize. É o clássico "808 slide".
- **Portamento** (tecla O): deslize rápido entre notas seguidas, marcado na nota de destino.
- Slide **só funciona em instrumentos nativos** do FL. Em VSTs como o Serum, use o portamento/glide do próprio plugin (📚).
- Até 16 grupos de cor permitem slides independentes.

### 8.5 Ajudas musicais ✅
- **Snap to scale**: prende as notas a um tom e escala.
- **Chord Stamp**: carimba acordes prontos; botão direito gera progressões.
- **Chord Progression Tool**: monta sequências de acordes (novo na linha 2026).
- **Ghost notes**: mostra notas de outros canais ao fundo (Alt+V). Blocos sólidos são do mesmo pattern; contornos vêm de patterns sobrepostos.
- **Waveform helper** (Alt+N): onda de áudio ao fundo para alinhar.
- **Compasso** definido por pattern (muda a grade e o metrônomo, não as notas).

### 8.6 Menu Tools 📚

| Ferramenta | Atalho usual | O que faz |
|---|---|---|
| Quantize | Alt+Q (rápido: Ctrl+Q) | Alinha notas à grade, com força ajustável |
| Chop | Alt+U (rápido: Ctrl+U) | Picota notas em pedaços, com padrões |
| Glue | Ctrl+G | Une notas encostadas (✅) |
| Articulate / legato | Alt+L (rápido: Ctrl+L) | Muda a duração: legato, staccato |
| Strum | Alt+S | Espalha o início das notas, como palhetada |
| Arpeggiate | Alt+A | Transforma acordes em arpejos |
| Flam | Alt+F | Adiciona golpe duplicado antes da nota |
| Claw machine | Alt+W | Remove fatias de tempo e junta o resto, criando variações |
| Limit | Alt+K | Força as notas a caber numa faixa e escala |
| Flip | Alt+Y | Espelha na horizontal ou vertical |
| Randomize | Alt+R | Gera ou varia notas e propriedades |
| Scale levels | Alt+X | Comprime ou expande velocity e outros valores |
| LFO | Alt+O | Desenha valores em forma de onda |
| Scripts | - | Scripts em Python para gerar e transformar notas |

A antiga Riff Machine perdeu o atalho no ícone Tools para o Chord Progression Tool na 2026.

---

## 9. Playlist ✅

Atalho F5. É onde a música é montada.

### 9.1 Ferramentas
Draw (P), Paint (B), Delete (D), Mute (T), **Slip Edit (S)** (move o conteúdo dentro do clip), Slice (C), Select (E), Zoom (Shift+Z), Play selected (Y). Shift troca Draw por Paint; Ctrl seleciona temporariamente.

### 9.2 Clips

| Tipo | Contém |
|---|---|
| Pattern clip | Notas e automação por eventos |
| Audio clip | Gravação ou sample |
| Automation clip | Curva de pontos controlando um parâmetro |

O ícone no canto do clip abre o menu: ouvir, trocar fonte, configurações do canal, **Make unique**, apagar, renomear. Clips de áudio ainda abrem Edison, NewTone, NewTime, separação de stems e deverb.

### 9.3 Faixas e tempo
- Renomear, colorir, mutar, agrupar, travar, clonar e **consolidar** (transformar em áudio).
- **Track mode**: liga instrumento, linha da Playlist e faixa do Mixer numa cadeia 1:1.
- **Marcadores** (Alt+T): seções, mudança de compasso, pontos de salto, loop.
- Ctrl+arrastar na régua seleciona um trecho; Ctrl+Insert / Ctrl+Delete insere ou remove tempo.

### 9.4 Edição
- **Stretch** (Shift+M): puxar a borda estica o áudio conforme o modo do sampler.
- **Fades** (Shift+F): fade in, fade out, ganho e crossfade.
- **Grupos** (Shift+G); Ctrl+G une clips selecionados.
- Ctrl+B duplica; Alt+Q quantiza; Shift+C localiza o clip.

### 9.5 Extras
- **Picker panel** (Alt+P): lista de patterns, áudios e automações.
- **Arrangements**: várias versões do arranjo compartilhando canais e Mixer.
- **Performance mode**: disparar clips ao vivo, para apresentação.

---

## 10. Mixer ✅

Atalho F9.

### 10.1 Estrutura
- **Até 500 faixas** de inserção. Canais novos vão para o Master.
- **Master**: efeitos e volume finais. Precisa ter saída selecionada.
- **Current**: recebe a faixa selecionada; bom para Edison ou Wave Candy.
- **Docks** esquerdo, central e direito; o central rola.
- 8 layouts (de Compact a Extra large). Alt+W alterna medidores para forma de onda.

### 10.2 Controles de faixa

| Controle | Função |
|---|---|
| Mute/Solo | Clique muta; botão direito faz solo; Alt+clique faz solo incluindo o roteamento |
| Pan | Posição estéreo |
| Stereo separation | Abre ou fecha a imagem; para a direita vai rumo ao mono |
| Phase invert | Inverte a polaridade da onda |
| Swap | Troca esquerda e direita |
| Volume fader | Atua **depois** dos efeitos. Cinza, verde (selecionada), laranja (armada) |
| Arm | Prepara para gravar |
| Track delay | Atraso em amostras; cinza = sem, laranja = automático, azul = manual |
| EQ de 3 bandas | Arraste para frequência e ganho; botão direito para largura |

### 10.3 Slots de efeito
- 25 por faixa na 26.2.
- O som passa **de cima para baixo**; a ordem muda o resultado.
- Clique na seta escolhe o efeito; botão direito abre o Plugin Picker.
- Arraste ou Shift+roda para reordenar.
- Knob de mix (o manual recomenda deixar em 100% e dosar dentro do plugin) e chave geral liga/desliga todos.
- Menu do slot: substituir, apagar, Patcherize, presets, estado reserva para comparar, linkar parâmetro, renomear, cor.

### 10.4 Roteamento
- Canal para faixa: caixa no Channel Rack ou **Ctrl+L** na faixa desejada.
- **Send**: ativar o botão na faixa de destino envia uma cópia pós-fader, com nível próprio. Uso típico: um reverb compartilhado.
- Envio pré-fader usa o plugin Fruity Send.
- **Sidechain**: envio silencioso (nível 0) que só alimenta plugins com entrada de sidechain. Uso típico: o kick abaixar o 808.
- **Entrada e saída** por faixa exigem driver ASIO.

### 10.5 Organização e exportação
F2 ou clique do meio renomeia, muda cor e ícone. A exportação pode separar cada faixa em um WAV.

---

## 11. Configurações do canal e Sampler

Abre ao clicar no botão do canal.

### 11.1 Aba Sample ✅

**Arquivo e conteúdo**: carregar, localizar no Browser, remover; manter em disco; resample; ler marcadores de região e de fatia.

**Reprodução**: Start offset (automatizável), Loop start/end, usar pontos de loop, ping pong.

**Declicking** (evita estalos): Out only (padrão, 10 ms), Transient (10 ou 20 ms), Generic (20 ms), Smooth (100 ms), Crossfade (200 ms), sem declicking.

**Time stretch / pitch**

| Controle ou modo | Efeito |
|---|---|
| PITCH | Muda o tom sem mudar a duração |
| MUL | Multiplica a duração |
| TIME | Define a duração (ou detecta/segue o tempo do projeto) |
| Resample | Tom e velocidade mudam juntos |
| Stretch / Stretch Pro | Preserva tom e tempo, com formante |
| e3 Generic / e3 Mono | Alta qualidade; Mono para voz |
| Slice stretch / Slice map | Para loops de percussão, preserva ataques |
| Auto | Escolhe sozinho |

**Processos pré-calculados** (alteram o sample, não automatizáveis): remover DC, inverter polaridade, **normalizar**, fade estéreo, **reverse**, trocar canais, corte de início, comprimento, fade in/out, crossfade, trim; boost, clip, EQ, ring mod, filtro passa-baixa com ressonância, reverb, stereo delay e pitch bend (POGO).

### 11.2 Teclado e tom 📚
- **Root note**: a nota em que o som toca sem alteração (padrão C5).
- **Fine tune**: ajuste em cents.
- **Add to key** e **Enable main pitch**: como o canal reage ao pitch global.
- Em um 808, confira se a afinação bate com o root note.

### 11.3 Aba Miscellaneous 📚 (keyboard tracking e Cut groups ✅)

| Seção | Parâmetros e uso |
|---|---|
| Levels adjustment | Ajustes extras de pan, volume, Mod X e Mod Y, úteis para automação relativa |
| Polyphony | Máximo de vozes, **Mono**, **Porta** (deslize) e tempo de slide |
| Time | Gate (corta a duração), shift (atrasa), swing |
| **Arpeggiator** | Direção (cima, baixo, vai e volta, aleatório), velocidade, gate, alcance em oitavas, tipo de acorde, repetição |
| **Echo delay / Fat mode** | Ecos das notas: quantidade, tempo, feedback, variação de pan, filtro e pitch, ping-pong |
| Tracking | Faz a tecla ou a velocity controlar volume, pan, Mod X e Mod Y |
| **Cut / Cut by** | Grupos de corte. Ex.: hi-hat fechado corta o aberto. "Cut itself" faz o canal cortar a si mesmo |

---

## 12. Envelopes, LFO e filtro

Aba do meio do Sampler (e de alguns instrumentos nativos). ✅ para a estrutura; 📚 para a lista de filtros.

Alvos: **Panning, Volume, Mod X, Mod Y, Pitch**. Há quatro envelopes (pan não tem) e cinco LFOs. Cada envelope precisa ser ligado no LED laranja. Sem o envelope de volume, o sample continua tocando depois de soltar a tecla.

### 12.1 Envelope (DAHDSR)

```
nível
 1 |        /‾‾‾‾\
   |       /      \
 S |      /        \________
   |     /                  \
 0 |____/                    \____
     DEL  ATT HOLD DEC  SUS   REL      tempo
                        (nível)  (depois de soltar a tecla)
```

| Knob | O que controla |
|---|---|
| Delay | Espera antes de começar |
| Attack | Tempo para subir ao máximo. Curto = batida seca; longo = som que "cresce" |
| Hold | Tempo parado no máximo |
| Decay | Tempo para cair até o sustain |
| Sustain | **Nível** mantido enquanto a tecla está pressionada |
| Release | Tempo para sumir depois de soltar |
| Tension | Curvatura côncava ou convexa de cada trecho |
| Amount | Quanto o envelope afeta o alvo (em Mod X, Mod Y e Pitch) |

Presets de envelope podem ser salvos (arquivo .fnv).

### 12.2 LFO (oscilador lento que "balança" o alvo)

| Controle | Função |
|---|---|
| Delay | Espera antes de o LFO começar |
| Attack | Quanto demora para chegar à intensidade total |
| Amount | Intensidade; para a esquerda inverte a fase |
| Speed | Velocidade |
| Formas | Seno, triângulo, quadrada 📚 |
| Tempo | Sincroniza com o BPM |
| Global | Roda livre; desligado, reinicia a cada nota |

LFO no volume = **tremolo**; no pitch = **vibrato**; no filtro = **wobble**; no pan = **autopan**.

### 12.3 Filtro
- **Mod X** = cutoff (onde o filtro corta); **Mod Y** = resonance (realce nesse ponto).
- **Fast LP** é leve. Com cutoff em 100% e ressonância em 0% o filtro é ignorado, que é o padrão.
- Outros tipos 📚: LP, BP (passa-banda), HP (passa-alta), Notch, LP x2, SVF LP, SVF LP x2.

---

## 13. Automação e curvas 📚

"Automação" é fazer um controle mudar sozinho ao longo da música.

### 13.1 Automation Clip
1. Botão direito no controle > **Create automation clip**.
2. O clip aparece na Playlist e no Channel Rack.
3. **Botão direito** na linha cria um ponto; arraste para mover.
4. A alça no meio de cada trecho ajusta a **tensão**.
5. Botão direito no ponto escolhe o tipo de curva e permite apagar ou digitar valor.

### 13.2 Tipos de curva
O manual do Gross Beat ✅ descreve estes, e os envelopes por pontos do FL usam uma família parecida:

| Tipo | Forma |
|---|---|
| Single curve | Curva simples (padrão) |
| Double / Alt curve | Formato em S |
| Hold | Degrau: segura e salta |
| Stairs / Smooth stairs | Escadinha (efeito glitch) |
| Pulse | Pulsos quadrados |
| Wave | Ondulação |
| Half sine | Meia senoide, bom para "tape stop" |

### 13.3 Outras formas de automatizar
- **Gravar movimentos**: armar Record e mexer nos knobs.
- **Edit events**: desenhar a curva dentro do pattern (Event Editor).
- **LFO no clip de automação**, para repetições.
- **Fruity Peak Controller**: o volume de um som controla um parâmetro.
- **Fruity Formula Controller**: curva a partir de fórmula.
- **Fruity Envelope Controller** ✅: 8 articuladores combinando envelope, LFO, teclado, velocity e Mod X/Y.
- **Fruity Keyboard Controller / X-Y / Voltage Controller**.

---

## 14. Gravação

- **Notas MIDI**: arme Record, escolha "Notes", toque. ✅
- **Automação**: idem, com "Automation". ✅
- **Áudio** (Producer ou superior): defina a entrada numa faixa do Mixer (ASIO), arme a faixa e grave na Playlist ou no Edison. ✅
- O assistente de gravação em um clique ajuda na configuração; não grave pela faixa Master. ✅
- **MIDI Logger e Audio Logger** (Tools): recuperam o que você tocou sem estar gravando. ✅

---

## 15. Edição de áudio 📚 (edições ✅)

| Ferramenta | Para que serve |
|---|---|
| **Edison** | Editor e gravador: cortar, normalizar, fade, reverse, loops, remover ruído, marcar regiões |
| **Slicex** | Fatia um loop e toca cada pedaço pelo teclado, com envelopes por fatia |
| **Fruity Slicer / Slicer 2** | Fatiador mais simples |
| **NewTone** | Correção de afinação nota a nota (estilo Melodyne) |
| **NewTime** | Ajuste de tempo (quantizar áudio) |
| **Pitcher / PitchHiker** | Autotune em tempo real |
| **Stem Separation** | Separa voz, bateria, baixo e outros |

---

## 16. Fundamentos de síntese 📚

Quase todo sintetizador segue este caminho:

```
OSCILADORES -> FILTRO -> AMPLIFICADOR -> EFEITOS -> saída
                 ^             ^
          envelopes e LFOs modulam tudo
```

| Termo | Significado |
|---|---|
| Oscilador | Gera a onda: seno (puro), triângulo (suave), quadrada (oca), serra (brilhante), ruído |
| Coarse / Fine | Afinação em semitons / cents |
| Unison / Detune | Várias cópias levemente desafinadas: som "gordo" |
| Sub | Oscilador uma oitava abaixo, para peso |
| Subtrativa | Começa rico e **filtra** |
| Aditiva | **Soma** senoides (harmônicos) |
| FM / PM | Um oscilador modula a frequência/fase de outro: sinos, baixos metálicos |
| Wavetable | Sequência de ondas; o knob de posição percorre entre elas |
| Sample | Toca uma gravação |
| Granular | Picota o áudio em "grãos" minúsculos e remonta |
| Espectral | Manipula os harmônicos do áudio |
| Modelagem física | Simula cordas, peles e tubos |
| Matriz de modulação | Tabela "fonte -> destino -> quantidade" |
| Macro | Um knob que mexe em vários parâmetros |

---

## 17. Instrumentos nativos 📚 (nomes e edições ✅)

| Instrumento | Edição mínima | O que é |
|---|---|---|
| 3x OSC | Fruity | Três osciladores simples; ótimo para aprender e para baixos |
| FLEX | Fruity | Player de presets com macros, filtro e efeitos |
| GMS (Groove Machine Synth) | Fruity | Sintetizador híbrido com efeitos |
| MiniSynth | Fruity | Subtrativo compacto |
| SimSynth | Fruity | Analógico virtual clássico |
| Fruity DX10 | Fruity | FM simples |
| Plucked! | Fruity | Cordas dedilhadas |
| BooBass | Fruity | Baixo elétrico |
| FL Keys | Fruity | Piano e teclas |
| Autogun | Fruity | Milhares de presets gerados |
| BassDrum | Fruity | Síntese de bumbo |
| Fruity Kick | Fruity | Bumbo sintético |
| Fruity DrumSynth Live | Fruity | Peças de bateria sintetizadas |
| Drumpad | Fruity | Percussão |
| FPC | Fruity | Bateria em pads estilo MPC, com camadas por velocity |
| BeepMap | Fruity | Transforma imagem em som |
| Speech Synthesizer | Fruity | Voz sintética (só Windows) |
| Wave Traveller | Fruity | Scratch de áudio |
| Fruity Granulizer | Fruity | Síntese granular |
| Fruity Slicer / Slicer 2 | Fruity | Fatiadores de loop |
| Channel Sampler / DirectWave Player | Fruity | Toca samples e instrumentos |
| Sytrus | Producer | FM, subtrativo e modulação em anel com 6 operadores, matriz e editor de envelopes |
| Slicex | Producer | Fatiador avançado |
| Kepler | Producer | Analógico virtual inspirado em clássicos |
| SoundFont Player | Producer | Arquivos .sf2 |
| Harmless | Signature | Aditivo com cara de subtrativo |
| DirectWave (completo) | Signature | Sampler multicamada com edição |
| Harmor | All Plugins | Aditivo avançado com ressíntese de áudio e imagem |
| Morphine | All Plugins | Aditivo com morphing |
| Ogun | All Plugins | Timbres metálicos e pratos |
| Sawer | All Plugins | Analógico vintage |
| Toxic Biohazard | All Plugins | FM e subtrativo híbrido |
| Sakura | All Plugins | Cordas por modelagem física |
| Drumaxx | All Plugins | Bateria por modelagem física |
| PoiZone | All Plugins | Subtrativo para leads e trance |
| Transistor Bass | All Plugins | Baixo ácido estilo TB-303 |
| Kepler Exo | All Plugins | Versão expandida da linha Kepler |

### 17.1 Fruity Kick (o do seu print)

| Parâmetro | Efeito |
|---|---|
| Frequência máxima | Tom do ataque inicial |
| Frequência mínima | Tom grave em que o bumbo termina |
| Decay de frequência | Velocidade da queda de tom ("punch") |
| Decay de volume | Duração do bumbo |
| Click | Estalo no ataque |
| Distortion | Sujeira e presença |

### 17.2 3x Osc (o do seu print)
Três osciladores, cada um com: forma de onda (seno, triângulo, quadrada, serra, serra arredondada, ruído ou sample próprio), volume, pan, coarse, fine, deslocamento de fase e detune estéreo. Não tem filtro nem envelope na tela principal: use a aba de envelope do canal (seção 12).

**Receita de 808**: osc 1 em seno; envelope de volume com attack zero, decay longo e sustain zero; um pouco de Soft Clipper no Mixer.

---

## 18. Serum 2 e ZENOLOGY

Os dois são **de terceiros**: não vêm com o FL e têm licença própria.

### 18.1 Serum 2 (Xfer Records) ✅

Sintetizador híbrido: wavetable, subtrativo, multisample, sample, granular e espectral.

| Bloco | Conteúdo |
|---|---|
| 3 osciladores principais | Cada um em um modo diferente, se quiser |
| Modo Wavetable | Percorre uma tabela de ondas (knob WT POS), com interpolação suave |
| Modo Multisample | Um sample por nota ou faixa; aceita .sfz |
| Modo Sample | Início e fim, loops, fatiamento, efeito tape stop |
| Modo Granular | Controle de tamanho, densidade e tom dos grãos |
| Modo Espectral | Ressíntese harmônica de samples em tempo real |
| Warp | Até dois ao mesmo tempo por oscilador (inclui FM, PD, ring mod, distorção) |
| Sub e Noise | Osciladores dedicados |
| Filtros | Dois, com opções de roteamento |
| LFOs | Até 10 |
| Matriz | Gerenciamento de modulações |
| Mixer interno | Balanceia fontes e barramentos |
| Sequência | Arpejador e sequenciador de clips |
| Efeitos | Rack próprio; entre as novidades, frequency shifter, novos reverbs e Overdrive |

📚 Uso típico: escolher a wavetable, ajustar WT POS e warp, ligar unison, passar pelo filtro, moldar com o Envelope 1 (volume) e arrastar um LFO até o knob que você quer mover.

### 18.2 ZENOLOGY (Roland) ✅

Sintetizador baseado no motor ZEN-Core, o mesmo de hardwares como FANTOM e JUPITER-X.

| Item | Detalhe |
|---|---|
| Estrutura | Até 4 "partials" (camadas) por timbre |
| Cada partial | Oscilador, filtro, amplificador, 2 LFOs e EQ |
| Ondas | Analógicas virtuais, Supersaw, ruído, PCM e PCM Sync |
| Filtros | 10 tipos, incluindo modelos clássicos |
| LFO | 11 formas, com Step LFO sincronizado |
| Efeitos | Mais de 90 |
| Expansões | Model Expansions (JUPITER-8, JUNO-106, SH-101, JX-8P, JD-800 e outras) |
| Versões | Lite (grátis com conta Roland), ZENOLOGY e Pro (edição profunda) |

---

## 19. Efeitos 📚

### 19.1 Equalização e filtro

| Plugin | Função |
|---|---|
| **Fruity Parametric EQ 2** | EQ de 7 bandas com analisador de espectro. Cada banda: frequência, ganho, largura e tipo (passa-baixa, passa-alta, passa-banda, notch, shelf grave/agudo, sino) |
| Fruity Parametric EQ | Versão anterior, 7 bandas |
| Fruity 7 Band EQ / Fruity Fast LP | EQ e filtro leves |
| EQUO | EQ gráfico que faz morphing entre curvas |
| Fruity Filter / Free Filter | Filtro com cutoff e ressonância |
| Fruity Love Philter | Várias unidades de filtro com envelopes |
| Frequency Splitter | Divide em faixas para processar separado |

**Regra prática**: passa-alta para limpar graves de tudo que não é kick ou baixo; corte estreito para tirar ressonância; reforço largo para dar cor.

### 19.2 Dinâmica

| Plugin | Função e parâmetros |
|---|---|
| Fruity Compressor | Threshold, ratio, gain, attack, release e tipo de joelho |
| **Fruity Limiter** | Limiter, compressor e gate numa janela; faz sidechain |
| Fruity Soft Clipper | THRES (onde começa a achatar) e POST (saída) |
| Pressure | Compressor estéreo (novo na 26.2) |
| **Maximus** | Compressor/limiter multibanda com curvas desenháveis; masterização |
| Soundgoodizer | Versão de um knob baseada no Maximus, com 4 modos (A a D) |
| Transient Processor / Transmitter | Controla ataque e sustain |
| Emphasis / Emphasizer | Realce e loudness |
| Fruity Balance / Panomatic | Volume e pan; autopan |

### 19.3 Reverb, delay e espaço

| Plugin | Função |
|---|---|
| **Fruity Reeverb 2** | Reverb clássico |
| **LuxeVerb** | Reverb avançado; ganhou modo Pitch Feedforward na 2026 (✅) |
| Fruity Convolver | Reverb por convolução: usa a "foto sonora" de um ambiente real |
| **Fruity Delay 3** | Eco com tempo sincronizado, feedback, filtro, modulação e caráter analógico |
| Fruity Delay 2 / Delay Bank | Delay simples; vários delays filtrados |
| Multiband Delay | Atraso por faixa de frequência |
| Stereo Enhancer / Stereo Shaper / Spreader | Largura estéreo |

**Parâmetros do Reeverb 2**

| Knob | Efeito |
|---|---|
| Low cut / High cut | Filtra o que entra no reverb |
| Predelay | Tempo antes do reverb aparecer (mantém o som na frente) |
| Room size | Tamanho do ambiente |
| Diffusion | Densidade das reflexões |
| Decay | Duração da cauda |
| High damping | Quanto os agudos morrem mais rápido |
| Bass multiplier / Crossover | Duração dos graves e onde eles começam |
| Stereo separation | Largura |
| Dry / Early reflections / Wet | Som original, primeiras reflexões, reverb |

Parecidos entre si: Reeverb 2 (rápido e leve), LuxeVerb (mais rico), Convolver (realista).

### 19.4 Modulação
Fruity Chorus, Hyper Chorus, Vintage Chorus (engrossa); Fruity Flanger, Flangus (efeito de "avião"); Fruity Phaser, Vintage Phaser (varredura); Frequency Shifter.

### 19.5 Distorção e cor
Fruity Blood Overdrive, Fruity Fast Dist, Fruity WaveShaper (curva de distorção desenhável), Fruity Squeeze (bitcrush), Distructor (cadeia de amp e distorção), Hardcore (pedais de guitarra), Low Lifter (graves).

### 19.6 Criativos e de voz

| Plugin | Função |
|---|---|
| **Gross Beat** (✅) | Guarda o áudio num buffer de 2 compassos e toca de volta com envelopes de tempo e volume |
| Effector | Vários efeitos num painel X/Y |
| Vocodex | Vocoder ("voz de robô") |
| Pitcher, PitchHiker, Pitch Shifter | Afinação e mudança de tom |
| Transporter | Efeito da linha All Plugins |
| VFX modules | Processam **notas** dentro do Patcher (arpejo, mapa de teclas, VFX Script) |

**Gross Beat em detalhe** ✅
- 36 slots de tempo (verdes) e 36 de volume (laranjas), cada um um desenho pronto.
- Envelope de tempo: o topo é o áudio em tempo real; quanto mais baixo o ponto, mais no passado. Trecho horizontal toca normal; inclinado muda tom e velocidade; degraus saltam no tempo.
- Envelope de volume: de 0% (base) a 100% (topo). É como se faz o "trance gate".
- Knobs: ATT (0 a 500 ms), REL (0 a 1000 ms), TNS (-100 a 100%), Volume (mix).
- HOLD repete um compasso. Trigger e Position Sync definem quando e de onde o slot começa.
- Slots podem ser disparados por MIDI ou automação.
- Usos: half-time, stutter, scratch, tape stop, sidechain falso.

### 19.7 Utilitários
Fruity Send, Fruity PanOMatic, Fruity Mute 2, Fruity Phase Inverter, Fruity LSD (player de soundfont/DLS antigo), Fruity NoteBook 2, Control Surface (cria painéis de knobs), Tuner.

### 19.8 Cadeias comuns (ponto de partida)

| Som | Ordem sugerida |
|---|---|
| Voz | Gate → EQ → Pitcher → Compressor → EQ → send de reverb e delay |
| 808 | EQ → Soft Clipper ou distorção leve → sidechain com o kick |
| Lead | EQ → Chorus → Delay → Reverb |
| Master | EQ suave → Maximus ou compressor leve → Limiter por último |

---

## 20. Plugins: como adicionar, Wrapper e Patcher 📚

**Instrumento**: menu Add, botão "+" do Channel Rack, Plugin Picker (F8) ou arrastar do Browser.

**Efeito**: selecione a faixa do Mixer > clique num slot > escolha.

**VST/AU/CLAP de terceiros** (formatos ✅):
1. Instale o plugin no computador.
2. Options > Manage plugins.
3. Confira as pastas e clique em **Find installed plugins**.
4. Marque a estrela para aparecer no menu Add.

**Wrapper** é a moldura em volta de todo plugin:
- Presets, mix, bypass e troca de plugin ("Replace" ✅).
- Aba de configurações: canais MIDI, portas, multi-saída, sidechain, tamanho do buffer, escala da janela.
- "Browse parameters" lista parâmetros para automatizar.
- Truque: mexa no knob do VST e use o menu **Tools > Last tweaked** para automatizar ou linkar.

**Patcher**: ambiente modular. Você liga plugins por cabos, em paralelo ou em série, cria uma superfície com seus próprios knobs e salva como um único preset. "Patcherize" converte um plugin existente. ✅

---

## 21. Visualizadores, controladores, FL Cloud e Gopher

| Item | Função |
|---|---|
| Wave Candy | Osciloscópio, espectro, espectrograma, vetorscópio |
| Fruity dB Meter / Spectroman | Volume e espectro |
| Fruity Big Clock | Relógio grande |
| **ZGameEditor Visualizer** | Cria vídeos com visual reativo à música |
| Fruity Video Player | Vídeo sincronizado (Signature+) |
| MIDI Out | Controla hardware externo ✅ |
| Fruity Voltage Controller | Sinais CV para sintetizadores modulares ✅ |
| FL Studio Remote | App para controlar o FL pelo celular ✅ |
| FL Studio Mobile Rack | Usa instrumentos do FL Mobile no desktop ✅ |
| FL Cloud | Sons, loops, backup de projetos, distribuição; há parte grátis e assinatura |
| Gopher | Assistente de IA; pode errar ✅ |

---

## 22. Configurações do programa 📚

Abrem com **F10** (menu Options).

| Aba | Principais opções |
|---|---|
| **Audio** | Driver (ASIO/FL Studio ASIO no Windows; Core Audio no Mac), buffer (menor = menos atraso, mais CPU), sample rate, entrada/saída, multithreading, Triple buffer, "Smart disable", qualidade de interpolação |
| **MIDI** | Dispositivos de entrada e saída, tipo de controlador (script), portas, sincronização, link automático |
| **General** | Idioma, escala da interface, animações, FPS, snap, níveis de undo, inicialização, template padrão |
| **Theme** | Cores, contraste, fundo |
| **File** | Pasta de dados do usuário, pastas extras do Browser, plugins externos, backup automático |
| **Project** | BPM, compasso, PPQ (resolução), lei de pan, título, autor, gênero |
| **Account / Debugging** | Conta e logs. No macOS há seletores separados de entrada e saída (✅) |

**Latência ao tocar**: reduza o buffer. **Áudio engasgando**: aumente o buffer, congele faixas e verifique o Plugin Performance Monitor.

---

## 23. Arquivos e exportação

### 23.1 Arquivos 📚

| Extensão | Conteúdo |
|---|---|
| .flp | Projeto |
| .zip | Projeto com samples (bom para enviar a alguém) |
| .fst | Preset de plugin, canal ou estado de faixa |
| .fsc | Partitura do Piano Roll |
| .fnv | Envelope |
| .mid | MIDI |

### 23.2 Exportar (Ctrl+R) ✅

| Formato | Opções |
|---|---|
| WAV | 16 ou 24 bits inteiro, 32 bits float |
| MP3 | Até 320 kbps |
| OGG | Até 450 kbps |
| FLAC | 16 ou 24 bits, compressão 0 a 8 |
| M4A | Disponível na lista de formatos |
| MIDI | Só notas e automação; rodar antes a macro de preparação |

Outras opções: estéreo ou mono; **split mixer tracks** (um WAV por faixa); interpolação (Linear, Hermite, Sinc 16 a 512); cauda (deixar, dar a volta para loops, ou cortar); dithering (só uma vez, na saída final); HQ em todos os plugins; ignorar limite de polifonia; aparar silêncio de PDC; ligar ou desligar efeitos.

---

## 24. Atalhos 📚 (vários confirmados nas seções acima)

| Tecla | Ação |
|---|---|
| F5 / F6 / F7 / F9 | Playlist / Channel Rack / Piano Roll / Mixer |
| F8 / Alt+F8 | Plugin Picker / Browser |
| F10 / F11 / F12 | Configurações / Info do projeto / Fechar janelas |
| Espaço / Ctrl+Espaço | Tocar e parar / pausar |
| L / R | PAT-SONG / gravar |
| Ctrl+S / Ctrl+Shift+S | Salvar / salvar como |
| Ctrl+N | Salvar nova versão |
| Ctrl+Z | Desfazer |
| Ctrl+R | Exportar |
| Ctrl+M / Ctrl+T / Ctrl+E | Metrônomo / teclado piano / step edit |
| F2 / F4 | Renomear / próximo pattern vazio |
| Ctrl+L | Rotear canal para faixa |
| Ctrl+K | Graph editor |
| Ctrl+J | Multilink |
| F1 / Alt+F1 | Ajuda / Gopher |

---

## 25. Passo a passo: do zero a um beat 📚

1. **File > New**. Defina o BPM (147, como no print, é comum em trap).
2. No Channel Rack, arraste kick, clap, hi-hat e um 808 do Browser.
3. Em modo PAT, clique nos quadrados para montar a bateria (seção 7.3).
4. Crie o Pattern 2 (F4) para a melodia.
5. Adicione um instrumento (3x Osc, FLEX, Serum). Botão direito > Piano roll.
6. Ligue o snap to scale e desenhe acordes e melodia.
7. No Pattern 3, faça o 808 seguindo a nota base dos acordes; use slides.
8. Volte à Playlist (F5), modo SONG, e pinte os patterns: intro, verso, refrão, final.
9. Selecione cada canal e, numa faixa livre do Mixer, Ctrl+L.
10. Ajuste volumes, depois EQ, compressão, sends de reverb e delay.
11. Automatize um filtro na transição (seção 13).
12. No Master, um limiter por último, sem passar de 0 dB.
13. Ctrl+R e exporte em WAV.

---

## 26. Guia de implementação para o seu projeto 🛠️

Tudo aqui é sugestão de arquitetura. Se o projeto for um app de música, use nome, ícones e visual próprios, e não samples ou presets do FL.

### 26.1 Modelo de dados (TypeScript)

```ts
type Project = {
  bpm: number;
  timeSignature: [number, number];
  ppq: number;                 // ticks por semínima, ex.: 96
  channels: Channel[];
  patterns: Pattern[];
  playlist: Clip[];
  mixer: MixerTrack[];         // índice 0 = master
};

type Channel = {
  id: string; name: string; color: string;
  kind: 'sampler' | 'synth' | 'audio' | 'automation' | 'layer';
  muted: boolean; pan: number; volume: number;   // pan -1..1, volume 0..1
  mixerTrack: number;
  instrument: PluginInstance;
  envelopes: Partial<Record<'pan'|'volume'|'modX'|'modY'|'pitch', Envelope>>;
  cutGroup?: number; cutBy?: number;
};

type Note = {
  channelId: string; pitch: number;              // MIDI 0..127
  start: number; length: number;                 // em ticks
  velocity: number; pan: number; release: number;
  finePitch: number; modX: number; modY: number;
  slide: boolean; porta: boolean; color: number; // 0..15
};

type Pattern = { id: string; name: string; notes: Note[]; swing?: number };

type Clip = { track: number; start: number; length: number; offset: number; muted: boolean } &
  ({ type: 'pattern'; patternId: string }
 | { type: 'audio'; channelId: string; fadeIn: number; fadeOut: number; gain: number }
 | { type: 'automation'; target: ParamRef; points: Point[] });

type ParamRef = { owner: string; param: string };
type Point = { x: number; y: number; tension: number;
               mode: 'curve'|'sCurve'|'hold'|'stairs'|'pulse'|'wave'|'halfSine' };

type MixerTrack = {
  name: string; color: string; volume: number; pan: number;
  stereoSep: number; muted: boolean; solo: boolean;
  invertPhase: boolean; swapLR: boolean;
  eq: EqBand[];                                  // 3 bandas
  slots: (PluginInstance | null)[];              // até 25
  sends: { to: number; level: number; sidechainOnly: boolean }[];
};

type PluginInstance = { pluginId: string; enabled: boolean; mix: number;
                        params: Record<string, number> };
type Envelope = { enabled: boolean; delay: number; attack: number; hold: number;
                  decay: number; sustain: number; release: number;
                  tension: [number, number, number]; amount: number };
type EqBand = { freq: number; gain: number; q: number; type: BiquadFilterType };
```

### 26.2 Curva com tensão

```ts
// t de 0 a 1; tension de -1 a 1 (0 = reta)
function curve(t: number, tension: number): number {
  if (Math.abs(tension) < 1e-4) return t;
  const k = tension * 6;
  return (Math.exp(k * t) - 1) / (Math.exp(k) - 1);
}
const interpolate = (a: Point, b: Point, x: number) => {
  const t = (x - a.x) / (b.x - a.x);
  return a.y + (b.y - a.y) * curve(t, a.tension);
};
```

### 26.3 Tempo e afinação

```ts
const secondsPerTick = (bpm: number, ppq: number) => 60 / (bpm * ppq);
const midiToHz = (n: number, a4 = 440) => a4 * 2 ** ((n - 69) / 12);
```

No FL, o C5 é o "dó central", que corresponde à nota MIDI 60. Em outras ferramentas o MIDI 60 costuma ser chamado de C4, então converta os nomes.

### 26.4 Áudio no navegador (Web Audio API)

| Recurso | Nó |
|---|---|
| Oscilador | `OscillatorNode` |
| Sample | `AudioBufferSourceNode` |
| Volume e envelopes | `GainNode` + automação de `AudioParam` |
| EQ e filtro | `BiquadFilterNode` |
| Compressor | `DynamicsCompressorNode` |
| Delay | `DelayNode` + ganho de feedback |
| Reverb | `ConvolverNode` |
| Distorção e clipper | `WaveShaperNode` |
| Pan | `StereoPannerNode` |
| Medidores e espectro | `AnalyserNode` |
| DSP próprio | `AudioWorklet` |

**Agendamento**: não use `setTimeout` para tocar as notas. Use um laço que olha cerca de 100 ms à frente e agenda com `audioContext.currentTime`. VSTs como o Serum não rodam no navegador; para isso seria preciso um app nativo (ex.: C++ com JUCE).

### 26.5 Componentes de interface

| Componente | Requisitos |
|---|---|
| Knob | Arrasto vertical, ajuste fino com Ctrl, reset com Alt+clique, menu no botão direito, tooltip na barra de dicas |
| Fader e medidor | Escala em dB, indicação de clipping |
| Step grid | Clique liga, direito apaga, destaque a cada 4 |
| Piano roll | Canvas, zoom, snap, ferramentas, faixa de velocity |
| Playlist | Canvas virtualizado, clips arrastáveis |
| Editor de curva | Pontos, alça de tensão, modos |
| Mixer | Faixas virtualizadas, cadeia de efeitos, sends |
| Janelas | Arrastar, encaixar, focar, fechar |

### 26.6 Ordem sugerida
1. Transporte, BPM e relógio de áudio.
2. Sampler e step sequencer.
3. Patterns e Piano Roll.
4. Mixer (volume, pan, mute, solo).
5. Playlist.
6. Sintetizador simples (3 osciladores, ADSR, filtro).
7. Efeitos (EQ, delay, reverb, compressor).
8. Automação, desfazer/refazer, salvar e exportar WAV.

---

## 27. Lacunas e fontes

**O que ficou raso ou não foi conferido**
- A maioria das descrições individuais de plugins (seções 17 e 19) vem de conhecimento geral. A exceção detalhada é o Gross Beat.
- As páginas do manual sobre o menu do Piano Roll e a de envelopes (endereço antigo) não abriram; a parte de envelopes foi conferida por trechos de busca.
- Os menus principais, o Browser, as configurações, o Patcher, o Edison e o Performance Mode não foram pesquisados página a página.
- As páginas do manual podem estar um pouco atrás da 26.2.
- No Gross Beat, o próprio manual diverge sobre as faixas de notas MIDI dos slots; teste no programa.

**Fontes consultadas**
- Editions: https://www.image-line.com/fl-studio-learning-content/fl-studio-online-manual/html/app_editions.htm
- Toolbar: https://www.image-line.com/fl-studio-learning-content/fl-studio-online-manual/html/toolbar_panels.htm
- Interface: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/basics_interface.htm
- Channel Rack: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/channelrack.htm
- Piano Roll: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/pianoroll.htm
- Playlist: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/playlist.htm
- Mixer: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/mixer.htm
- Sampler: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/chansettings_sampler.htm
- Envelopes: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/chansettings_ins.htm
- Gross Beat: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/plugins/Gross%20Beat.htm
- Exportação: https://www.image-line.com/fl-studio-learning/fl-studio-online-manual/html/fformats_save_export.htm
- Versões: https://www.image-line.com/fl-studio/release
- Serum 2: https://xferrecords.com/web-manual/serum-2/welcome e https://static.xferrecords.com/Serum%202%20What's%20New.pdf
- ZENOLOGY: https://www.roland.com/global/products/rc_zenology/
