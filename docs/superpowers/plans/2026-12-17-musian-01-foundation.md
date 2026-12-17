# Musian — Plano 01: Fundação (motor + linha do tempo de áudio)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** App Android "Musian" que importa arquivos de áudio como faixas, os posiciona numa linha do tempo e os toca com transporte (play/stop/loop/BPM) via motor C++ de baixa latência.

**Architecture:** Motor C++20 independente de UI (`engine/`), testado no host com GoogleTest, exposto por uma API C (`musian_engine.h`) e consumido pelo Flutter via `dart:ffi`. Thread de áudio sem alocação/lock; comandos chegam por fila SPSC lock-free. Backend Oboe no Android; backend "null/offline" para testes.

**Tech Stack:** C++20, CMake ≥3.22, GoogleTest, Oboe 1.9, dr_wav/dr_flac/dr_mp3 (single-header), r8brain-free-src, Flutter 3.x (Dart 3), `ffi`, `file_picker`, `flutter_riverpod`, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-17-nitrous-daw-design.md`

**Planos seguintes (fora deste):** 02 Edição de sample (stretch/pitch Rubber Band, chop); 03 Pads + sequenciador + 808 + piano roll; 04 Gravação de voz + compensação de latência; 05 Mixer + plugins; 06 `.nproj` + exportação + compartilhamento; 07 Polimento visual Nitrous. Cada um ganha seu próprio plano ao começar.

## Global Constraints
- Nome do app/pacote: `Musian`; applicationId `com.musian.app`; repo `github.com/ianeusantiago/musian`.
- Android minSdk 29 (Android 10+).
- Áudio interno 32-bit float; soma do mix em `double`; taxa padrão do projeto 48000 Hz (44100/96000 aceitos).
- Thread de áudio: zero alocação, zero mutex, zero I/O.
- Resample de samples com r8brain (qualidade 24-bit).
- Cores: base branco frio `#F7F8FA`, texto `#0A0A0B`, destaque roxo `#6B2BD9` (só em elementos "vivos": playhead, play ativo, seleção).
- Licenças GPL permitidas (uso pessoal).

## Review Focus
1. Arquivo de áudio com taxa diferente da do projeto (44.1k num projeto 48k) → toca na altura e duração corretas (teste em Task 4).
2. Arquivo mono → toca centralizado nos dois canais, sem perder 3 dB inesperados (Task 4/5).
3. Arquivo corrompido/formato não suportado → erro reportado, app não fecha (Tasks 4 e 8).
4. Soma de muitas faixas acima de 0 dBFS → sem wraparound/NaN; master não gera valores não finitos (Task 5).
5. Loop com fim antes do início ou BPM 0/negativo → rejeitado, transporte permanece válido (Task 3).

---

## File Structure
```
engine/
  CMakeLists.txt
  include/musian/musian_engine.h      # API C pública (única fronteira com Dart)
  src/core/spsc_queue.h               # fila lock-free
  src/core/transport.{h,cpp}          # posição, BPM, loop
  src/core/audio_buffer.h             # buffer não-intercalado float
  src/io/audio_file.{h,cpp}           # decodificar + resample
  src/core/timeline.{h,cpp}           # faixas, clipes, render/mix
  src/engine.{h,cpp}                  # orquestra: comandos -> timeline -> device
  src/engine_c_api.cpp                # implementação da API C
  src/platform/audio_device.h         # interface de dispositivo
  src/platform/oboe_device.cpp        # Android
  third_party/ (dr_libs, r8brain, via FetchContent)
  tests/*.cpp
app/                                  # projeto Flutter
  lib/engine/musian_ffi.dart          # bindings
  lib/engine/engine_service.dart      # wrapper Dart idiomático
  lib/theme/musian_theme.dart         # tokens Nitrous
  lib/state/project_state.dart        # Riverpod
  lib/ui/home_screen.dart
  lib/ui/timeline_screen.dart
  lib/ui/widgets/{transport_bar,track_lane,waveform}.dart
  android/app/build.gradle(.kts), android/app/src/main/cpp -> engine via CMake
.github/workflows/ci.yml
```

---

### Task 1: Repositório, build do motor e CI

**Files:** Create `README.md`, `.gitignore`, `engine/CMakeLists.txt`, `engine/tests/smoke_test.cpp`, `.github/workflows/ci.yml`

**Interfaces:** Produces: alvo CMake `musian_engine` (STATIC) e `musian_tests`; opção `MUSIAN_BUILD_TESTS` (ON no host, OFF no Android).

- [ ] **Step 1:** `git init` no diretório de trabalho; `git remote add origin https://github.com/ianeusantiago/musian.git`; branch `main`.
- [ ] **Step 2:** Escrever `smoke_test.cpp` com `TEST(Smoke, Builds){ EXPECT_EQ(1,1); }`.
- [ ] **Step 3:** `engine/CMakeLists.txt`: C++20, `-Wall -Wextra -Werror` (MSVC `/W4 /WX`), GoogleTest v1.15.2 via FetchContent, `enable_testing()`, `gtest_discover_tests`.
- [ ] **Step 4:** Rodar `cmake -S engine -B build/engine && cmake --build build/engine && ctest --test-dir build/engine --output-on-failure`. Esperado: 1 teste PASS.
- [ ] **Step 5:** `ci.yml`: job `engine` (ubuntu-latest: cmake build + ctest) e job `app` (subosito/flutter-action, `flutter analyze` + `flutter test` em `app/`, ativado a partir da Task 8).
- [ ] **Step 6:** Commit `chore: scaffold engine build and CI`.

### Task 2: Fila SPSC lock-free

**Files:** Create `engine/src/core/spsc_queue.h`, Test `engine/tests/spsc_queue_test.cpp`

**Interfaces:** Produces: `template<class T, size_t N> class SpscQueue { bool push(const T&); bool pop(T&); }` (N potência de 2, capacidade N-1, `std::atomic<size_t>` com acquire/release).

- [ ] **Step 1:** Testes: `PushPopOrder` (push 1,2,3 → pop 1,2,3); `FullReturnsFalse` (N=4 aceita 3, 4º falha); `EmptyPopFalse`; `ThreadedTransfer` (produtor 1e6 ints, consumidor recebe todos em ordem).
- [ ] **Step 2:** Rodar → FAIL (não compila).
- [ ] **Step 3:** Implementar.
- [ ] **Step 4:** Rodar → PASS.
- [ ] **Step 5:** Commit `feat(engine): lock-free SPSC queue`.

### Task 3: Transport

**Files:** Create `engine/src/core/transport.{h,cpp}`, Test `engine/tests/transport_test.cpp`

**Interfaces:** Produces:
```cpp
class Transport {
 public:
  explicit Transport(int sampleRate);
  void play(); void stop();            // stop volta para loopStart se loop ativo, senão 0
  bool isPlaying() const;
  bool setBpm(double bpm);             // aceita 20..999, senão false
  double bpm() const;
  bool setLoop(int64_t start, int64_t end, bool enabled); // false se end<=start ou start<0
  void setPosition(int64_t frame);
  int64_t position() const;
  // Avança n frames; escreve até 2 segmentos contíguos (por wrap de loop).
  struct Segment { int64_t timelineFrame; int bufferOffset; int length; };
  int advance(int n, Segment out[2]);  // retorna nº de segmentos; 0 se parado
  double framesPerBeat() const;        // sampleRate*60/bpm
};
```
- [ ] **Step 1:** Testes: `StoppedAdvancesNothing`; `PlayAdvances` (48k, advance 256 → pos 256, 1 segmento {0,0,256}); `LoopWraps` (loop 0..1000, pos 900, advance 256 → segmentos {900,0,100},{0,100,156}, pos 156); `RejectsBadBpm` (0, -5, 1000 → false, bpm continua 120); `RejectsBadLoop` (end==start → false); `FramesPerBeat` (48k, 120 bpm → 24000).
- [ ] **Step 2:** FAIL. **Step 3:** Implementar. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(engine): transport with loop and bpm`.

### Task 4: Decodificação e resample de arquivos

**Files:** Create `engine/src/core/audio_buffer.h`, `engine/src/io/audio_file.{h,cpp}`, Test `engine/tests/audio_file_test.cpp`, fixtures geradas no teste (escreve WAV via dr_wav em diretório temporário).

**Interfaces:** Produces:
```cpp
struct AudioBuffer { int channels; int64_t frames; std::vector<std::vector<float>> data; }; // não-intercalado
enum class LoadError { None, NotFound, Unsupported, Corrupt };
struct LoadResult { std::shared_ptr<const AudioBuffer> buffer; LoadError error; int sourceRate; };
LoadResult loadAudioFile(const std::string& path, int targetRate); // sempre 2 canais na saída
```
Mono → duplicado L=R (mesma amplitude, sem atenuação). Formatos: WAV, FLAC, MP3 por extensão + magic bytes. Resample r8brain `CDSPResampler24` quando `sourceRate != targetRate`.

- [ ] **Step 1:** Testes: `LoadsStereoWav48k` (seno 1 kHz, 48000 frames → frames==48000, channels==2); `MonoBecomesStereo` (L==R amostra a amostra, pico igual ao original ±1e-6); `Resamples44100To48000` (44100 frames de seno 1 kHz → frames==48000±2 e frequência medida por cruzamentos de zero = 1000±2 Hz); `MissingFile` → `NotFound`; `GarbageFile` (bytes aleatórios .wav) → `Corrupt` ou `Unsupported`, sem crash; `TxtExtension` → `Unsupported`.
- [ ] **Step 2:** FAIL. **Step 3:** Adicionar dr_libs (commit fixo) e r8brain-free-src (tag 6.5) via FetchContent; implementar. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(engine): decode wav/flac/mp3 and resample`.

### Task 5: Timeline e mixagem

**Files:** Create `engine/src/core/timeline.{h,cpp}`, Test `engine/tests/timeline_test.cpp`

**Interfaces:** Consumes `AudioBuffer`, `Transport::Segment`. Produces:
```cpp
struct Clip { int id; std::shared_ptr<const AudioBuffer> buffer; int64_t start; int64_t offset; int64_t length; float gain; };
struct Track { int id; std::vector<Clip> clips; float volume=1; float pan=0; bool mute=false, solo=false; };
struct TimelineSnapshot { std::vector<Track> tracks; };   // imutável, trocado atomicamente
// Renderiza [frame, frame+n) em outL/outR (sobrescreve). Soma em double, saída float.
void renderTimeline(const TimelineSnapshot&, int64_t frame, int n, float* outL, float* outR);
```
Pan: lei de potência constante (-3 dB no centro aplicada como cos/sin normalizado de modo que pan=0 → ganho 1.0 em ambos — ou seja, `gL = cos((pan+1)π/4)*√2`, `gR = sin((pan+1)π/4)*√2`). Solo: se alguma faixa tem solo, só faixas solo tocam. Saída final: NaN/Inf viram 0 (sem clip rígido; limitador vem no Plano 05).

- [ ] **Step 1:** Testes: `ClipPlaysAtStart` (clip DC 0.5 em start=100; render 0..256 → amostras 0–99 = 0, 100–255 = 0.5); `OffsetAndLength` respeitados; `TwoTracksSum` (0.5+0.25=0.75); `MuteSilences`; `SoloIsolates`; `PanHardLeft` (pan=-1 → R≈0, L≈√2·x); `CenterPanUnity` (pan 0 → L=R=x); `ManyTracksNoNaN` (64 faixas a 1.0 → saída 64.0 finita); `NanSanitized` (buffer com NaN → saída 0).
- [ ] **Step 2:** FAIL. **Step 3:** Implementar. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(engine): timeline render and mix`.

### Task 6: Engine + API C + render offline

**Files:** Create `engine/src/engine.{h,cpp}`, `engine/src/engine_c_api.cpp`, `engine/include/musian/musian_engine.h`, `engine/src/platform/audio_device.h`, Test `engine/tests/engine_api_test.cpp`

**Interfaces:** Produces (C API, todas `extern "C"`):
```c
typedef struct MusianEngine MusianEngine;
MusianEngine* musian_create(int sample_rate);
void musian_destroy(MusianEngine*);
int  musian_start_device(MusianEngine*);          // 0 ok; <0 erro (sem device no host → -1)
void musian_stop_device(MusianEngine*);
int  musian_add_track(MusianEngine*);             // retorna track id
int  musian_load_clip(MusianEngine*, int track_id, const char* path, int64_t start_frame); // clip id ou <0 (= -LoadError)
int  musian_move_clip(MusianEngine*, int clip_id, int track_id, int64_t start_frame);
int  musian_remove_clip(MusianEngine*, int clip_id);
int64_t musian_clip_length(MusianEngine*, int clip_id);
int  musian_clip_peaks(MusianEngine*, int clip_id, float* out_min_max, int bins); // waveform p/ UI
void musian_set_track_volume(MusianEngine*, int track_id, float v);
void musian_set_track_pan(MusianEngine*, int track_id, float p);
void musian_set_track_mute(MusianEngine*, int track_id, int m);
void musian_set_track_solo(MusianEngine*, int track_id, int s);
void musian_play(MusianEngine*); void musian_stop(MusianEngine*);
int  musian_set_bpm(MusianEngine*, double bpm);
int  musian_set_loop(MusianEngine*, int64_t s, int64_t e, int enabled);
int64_t musian_position(MusianEngine*);
void musian_master_peak(MusianEngine*, float* l, float* r); // pico desde a última leitura
// Para testes/exportação: processa como se fosse o callback.
void musian_render_offline(MusianEngine*, float* out_interleaved, int frames);
```
Edições (load/move/volume) acontecem na thread de controle: constroem novo `TimelineSnapshot` e publicam via `SpscQueue<std::shared_ptr<...>*>`; a thread de áudio troca o ponteiro e devolve o antigo por uma segunda fila para liberação fora da thread de áudio. Transporte (play/stop/bpm/loop) também via fila de comandos.

`AudioDevice` interface: `virtual bool open(int rate, std::function<void(float* interleaved, int frames)> cb)=0; virtual void close()=0; virtual int bufferFrames() const=0;`

- [ ] **Step 1:** Testes: `OfflineRenderPlaysClip` (WAV DC 0.5 → load em 0, play, render 512 → amostras ≈0.5); `StoppedRendersSilence`; `LoopRender` (loop 0..1000, render 2000 frames → amostra 1000 == amostra 0); `BadFileReturnsNegative`; `PeaksBins` (100 bins, min ≤ max, max ≈ 0.5); `MasterPeakResets`.
- [ ] **Step 2:** FAIL. **Step 3:** Implementar. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(engine): engine facade and C API`.

### Task 7: Backend Oboe e build Android

**Files:** Create `engine/src/platform/oboe_device.cpp`, `engine/android/CMakeLists.txt` (shared lib `musian_engine` para o app), Modify `engine/CMakeLists.txt`

**Interfaces:** Consumes `AudioDevice`. Produces `libmusian_engine.so` (arm64-v8a, x86_64) com a API C da Task 6; `musian_start_device` usa Oboe.

- [ ] **Step 1:** `OboeDevice`: `PerformanceMode::LowLatency`, `SharingMode::Exclusive` (fallback Shared), `AudioFormat::Float`, 2 canais, taxa do projeto (Oboe faz conversão se o HW diferir), `setBufferSizeInFrames(2*framesPerBurst)`; reabre o stream em `onErrorAfterClose` (fone desconectado).
- [ ] **Step 2:** Oboe 1.9.3 via `find_package(oboe REQUIRED CONFIG)` (prefab do AAR `com.google.oboe:oboe:1.9.3`).
- [ ] **Step 3:** Verificar compilação cruzada: build via Gradle na Task 8 (`flutter build apk --debug`) → sem erros. Testes de host continuam PASS.
- [ ] **Step 4:** Commit `feat(engine): oboe low-latency device`.

### Task 8: App Flutter — tema, FFI e linha do tempo

**Files:** Create `app/` (`flutter create --org com.musian --project-name musian --platforms android app`), arquivos de `lib/` listados na File Structure, `app/test/*`. Modify `app/android/app/build.gradle.kts` (minSdk 29, `externalNativeBuild { cmake { path "../../../engine/android/CMakeLists.txt" } }`, `buildFeatures { prefab = true }`, dependência oboe), nome exibido `Musian`.

**Interfaces:** Consumes API C (Task 6). Produces:
```dart
class EngineService {            // implements EngineApi (interface p/ fake em testes)
  Future<void> init({int sampleRate = 48000});
  int addTrack();
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame); // lança MusianLoadException
  void moveClip(int clipId, int trackId, int startFrame);
  Float32List peaks(int clipId, int bins);
  void play(); void stop(); bool setBpm(double bpm);
  int get position; (double, double) masterPeak();
}
```
`ProjectState` (Riverpod `Notifier`): `tracks: List<TrackModel>`, `bpm`, `isPlaying`, `positionFrames`; ações `importAudio()`, `togglePlay()`, `setBpm()`, `moveClip()`.

UI (horizontal, estilo GarageBand com tema Nitrous):
- `HomeScreen`: fundo `#F7F8FA`, "N" geométrico grande, botão "Novo projeto".
- `TimelineScreen`: `TransportBar` no topo (play/stop, BPM, visor de posição em fonte mono `compás.tempo`, medidor master); coluna de cabeçalho de faixa à esquerda (nome, volume, mute/solo); lanes com clipes em pastel dessaturado e `Waveform` dos peaks; playhead roxo `#6B2BD9` atualizado por `Ticker`; botão "+" → `file_picker` (wav, flac, mp3) → nova faixa.
- Erro de importação → `SnackBar` "Não foi possível abrir este arquivo", app continua.

- [ ] **Step 1:** Testes de widget com `FakeEngine`: `importAddsTrack` (importAudio → 1 faixa, 1 clipe); `playTogglesIcon`; `bpmRejectsZero` (setBpm(0) mantém 120); `importErrorShowsSnackbar`.
- [ ] **Step 2:** `flutter test` → FAIL. **Step 3:** Implementar. **Step 4:** `flutter analyze` sem issues; `flutter test` PASS; `flutter build apk --debug` OK.
- [ ] **Step 5:** Commit `feat(app): timeline UI with ffi engine`.

### Task 9: Verificação no aparelho e publicação

- [ ] **Step 1:** Com o celular por USB (depuração ativada): `flutter run --release`; importar dois samples (um 44.1k, um mono), tocar, loop, mover clipe. Esperado: sem estalos, altura correta.
- [ ] **Step 2:** README: o que é, como compilar (Flutter, Android SDK/NDK, CMake), status do roadmap (Planos 01–07).
- [ ] **Step 3:** `git push -u origin main`; confirmar CI verde no GitHub.
