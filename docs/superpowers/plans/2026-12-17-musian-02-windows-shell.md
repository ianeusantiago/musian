# Musian 02 — Windows audio + visual shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Musian runs as a Windows desktop app: the existing C++ engine plays audio through WASAPI, and the Flutter UI shows the FL-Studio-like shell (menu, toolbar/transport, browser, playlist, floating internal windows) in the Lab White and Smoke themes.

**Architecture:** The engine gains a `WasapiDevice` behind the existing `AudioDevice` interface and is built as `musian_engine.dll` by the Flutter Windows runner's CMake (add_subdirectory). The Flutter app's mobile UI is replaced by a desktop shell built from small widgets: theme tokens, glass chrome, procedural PCB painter, flat knob, internal window manager, playlist with FL-style waveforms. Engine bindings, `EngineApi`, `LoadGate` and Riverpod stay.

**Tech Stack:** C++20, WASAPI (shared mode, event-driven), CMake + MSVC (Flutter Windows runner) and clang (host tests), Flutter 3.50.3 Windows desktop, Riverpod 3, googletest, flutter_test.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (sections 4, 6, 7 steps 1–2, 9). Visual reference: `.superpowers/brainstorm/1728-1797545206/content/musian-v4.html` (mockup v4, approved).

## Global Constraints

- Windows 10/11 x64. Flutter 3.50.3. Engine C++20, `-Wall -Wextra -Werror` / `/W4 /WX` on our code.
- No blocking calls, allocation or locks on the audio thread.
- Theme names are exactly **Lab White** and **Smoke** (user requirement).
- Base colors: Lab White `#F4F4F6`; Smoke `#16161C` / `#2A2A30`; Nitrous purple `#753BBD`; record orange `#F26A1B`; CRT phosphor `#C9B6FF`.
- Glass (purple translucent plastic) only on chrome: menu bar, toolbar/transport, internal-window title bars. Content areas opaque. No glass on glass.
- Glass gradient ≈ `rgba(105,25,215,.58)` → `rgba(52,0,125,.74)`, low blur (σ≈3), high saturation, top specular highlight, dark inner edge.
- Procedural PCB: traces at 0/45/90°, vias, chips with pins; never tiles; seed differs per theme.
- Knobs: flat circles seen from above (no cylindrical side), radial gradient + highlight, dark indicator line, soft shadow. Toolbar knobs: VOL (yellow), PITCH (translucent purple), SWING (orange), with labels.
- Waveforms: mirrored around the center axis, peak + RMS layers, height proportional to amplitude.
- Fonts: Segoe UI Variable for UI; JetBrains Mono bundled for numbers.
- Motion: springs, bounce 0–0.15, 0.3–0.5 s.
- No Image-Line / Porsche / Atlantic marks; no Nitrous "N".
- Never commit/push to the remote unless the user asks; local commits on the feature branch are fine.

## Review Focus

1. No audio device present / device unplugged while playing → `startDevice` returns an error, app shows the retry banner, no crash; unplug marks `healthy()==false`.
2. Device mix format is not 48 kHz float (e.g. 44.1 kHz) → engine still plays at correct pitch (WASAPI `AUTOCONVERTPCM | SRC_DEFAULT_QUALITY`).
3. Internal window dragged off-screen or app window resized smaller → window stays reachable (title bar clamped inside the workspace).
4. Knob dragged past min/max or double-clicked → value clamps to range / resets to default.
5. Theme switch at runtime → every surface (including PCB, cached) repaints in the new theme without restart.

---

## File Structure

```
engine/include/musian/musian_engine.h          (modify: MUSIAN_API dllexport on Windows)
engine/src/platform/audio_device.h              (modify: createWasapiDevice on _WIN32)
engine/src/platform/wasapi_device.cpp           (create)
engine/tests/wasapi_device_test.cpp             (create, _WIN32 only)
engine/CMakeLists.txt                           (modify)
app/windows/**                                  (create via flutter create; CMakeLists modified)
app/lib/engine/musian_ffi.dart                  (modify: per-platform library name)
app/lib/theme/musian_palette.dart               (create: Lab White / Smoke tokens)
app/lib/theme/settings.dart                     (create: theme + glass intensity provider)
app/lib/ui/chrome/glass_panel.dart              (create)
app/lib/ui/chrome/pcb_painter.dart              (create)
app/lib/ui/controls/knob.dart                   (create)
app/lib/ui/windows/window_manager.dart          (create: model + provider)
app/lib/ui/windows/internal_window.dart         (create: widget)
app/lib/ui/shell/menu_bar.dart, toolbar.dart, browser_panel.dart, playlist.dart, desktop_shell.dart (create)
app/lib/ui/widgets/waveform.dart                (modify: FL-style mirrored peak+RMS)
app/lib/ui/home_screen.dart, timeline_screen.dart, widgets/track_lane.dart, widgets/transport_bar.dart (delete)
.github/workflows/ci.yml                        (modify: windows engine + app jobs)
```

---

### Task 1: WasapiDevice in the engine

**Files:**
- Create: `engine/src/platform/wasapi_device.cpp`, `engine/tests/wasapi_device_test.cpp`
- Modify: `engine/src/platform/audio_device.h`, `engine/include/musian/musian_engine.h`, `engine/CMakeLists.txt`, `.github/workflows/ci.yml`

**Interfaces:**
- Produces: `std::unique_ptr<musian::AudioDevice> musian::createWasapiDevice();` and `createAudioDevice()` returning it on `_WIN32`. `MUSIAN_API` = `__declspec(dllexport)` when `_WIN32 && MUSIAN_BUILDING_DLL`, `__declspec(dllimport)` when `_WIN32 && MUSIAN_ENGINE_SHARED_IMPORT`, else unchanged.

- [ ] **Step 1: Write the failing tests** in `engine/tests/wasapi_device_test.cpp` (whole file inside `#ifdef _WIN32`):

```cpp
TEST(WasapiDevice, OpensDefaultEndpointAndCallsBack) {
  auto dev = musian::createWasapiDevice();
  std::atomic<int> calls{0};
  if (!dev->open(48000, [&](float* out, int n) { std::fill(out, out + 2 * n, 0.f); calls++; }))
    GTEST_SKIP() << "no output device on this machine";
  std::this_thread::sleep_for(std::chrono::milliseconds(200));
  dev->close();
  int after = calls.load();
  EXPECT_GT(after, 0);
  EXPECT_GT(dev->bufferFrames(), 0);
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  EXPECT_EQ(calls.load(), after);  // no callback after close()
}
TEST(WasapiDevice, CloseWithoutOpenAndDoubleCloseAreSafe) { auto d = musian::createWasapiDevice(); d->close(); d->close(); }
TEST(WasapiDevice, ReopenAfterClose) { /* open → close → open again succeeds (or both skip) */ }
TEST(WasapiDevice, EngineStartStopViaCApi) { /* musian_create(48000); musian_start_device returns 0 or skip if -1/-2; musian_stop_device; musian_destroy */ }
```

- [ ] **Step 2: Run** `cmake -S engine -B build/engine-win -G Ninja && cmake --build build/engine-win && ctest --test-dir build/engine-win -R Wasapi` → FAIL (createWasapiDevice undefined).

- [ ] **Step 3: Implement `WasapiDevice`** in `wasapi_device.cpp`: COM init (MTA) on its own render thread; default render endpoint via `IMMDeviceEnumerator`; `IAudioClient` shared mode, event-driven (`AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUTOCONVERTPCM | SRC_DEFAULT_QUALITY`), requested format 32-bit float stereo at the engine's rate, buffer 10 ms; thread priority via `AvSetMmThreadCharacteristicsW(L"Pro Audio")`; render loop fills `GetBuffer` with the callback (the callback's buffer is preallocated at open, max buffer frames). `close()` signals stop, joins the thread, releases COM objects. On `AUDCLNT_E_DEVICE_INVALIDATED` set `healthy=false` and exit the loop (no reopen in this plan). Link `ole32 avrt` on WIN32. Add the `MUSIAN_API` Windows branch; define `MUSIAN_BUILDING_DLL` when `MUSIAN_ENGINE_SHARED` on WIN32. Add `tests/wasapi_device_test.cpp` to `musian_tests` on WIN32.

- [ ] **Step 4: Run** the full suite → all prior 48 tests + Wasapi tests PASS (or SKIP only when no device).

- [ ] **Step 5: CI:** add job `engine-windows` (`windows-latest`, configure/build/ctest, MSVC default generator). Wasapi tests skip on the headless runner; build must be warning-clean under `/W4 /WX`.

- [ ] **Step 6: Commit** `feat(engine): WASAPI output device for Windows`.

### Task 2: Flutter Windows target playing a WAV

**Files:**
- Create: `app/windows/` (`flutter create --platforms=windows .` inside `app/`)
- Modify: `app/windows/CMakeLists.txt`, `app/lib/engine/musian_ffi.dart`, `README.md`
- Test: `app/test/ffi_library_name_test.dart`

**Interfaces:**
- Produces: `String musianLibraryName({required bool isWindows, required bool isAndroid})` in `musian_ffi.dart` returning `'musian_engine.dll'` / `'libmusian_engine.so'`; `MusianBindings.open()` uses it with `Platform`.

- [ ] **Step 1: Test** `musianLibraryName(isWindows: true, isAndroid: false) == 'musian_engine.dll'` and Android → `'libmusian_engine.so'`; neither → throws `UnsupportedError`.
- [ ] **Step 2:** `flutter test test/ffi_library_name_test.dart` → FAIL.
- [ ] **Step 3: Implement** the function; generate the Windows runner; in `app/windows/CMakeLists.txt` add `set(MUSIAN_ENGINE_SHARED ON)`, `set(MUSIAN_BUILD_TESTS OFF)`, `add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../../engine" musian_engine_build)` and install `$<TARGET_FILE:musian_engine>` into `${INSTALL_BUNDLE_LIB_DIR}` alongside the plugins.
- [ ] **Step 4:** `flutter test` (all) PASS; `flutter build windows --debug` succeeds; `build/windows/x64/runner/Debug/musian_engine.dll` exists.
- [ ] **Step 5: Manual check:** `flutter run -d windows`, import a WAV with the existing UI, press play → audio is heard. Record the result in the task report.
- [ ] **Step 6:** README: Windows build instructions. CI: add `flutter build windows` job on `windows-latest`. Commit `feat(app): Windows desktop target with bundled engine DLL`.

### Task 3: Theme tokens and settings

**Files:** Create `app/lib/theme/musian_palette.dart`, `app/lib/theme/settings.dart`; modify `app/lib/theme/musian_theme.dart`, `app/pubspec.yaml` (bundle `assets/fonts/JetBrainsMono-Regular.ttf`, OFL license file alongside). Test `app/test/theme_test.dart`.

**Interfaces:**
- Produces: `enum MusianThemeId { labWhite, smoke }` with `String get displayName` → `'Lab White'` / `'Smoke'`; `class MusianPalette` (immutable, `ThemeExtension<MusianPalette>`) with fields `base, panel, content, contentAlt, gridLine, text, textMuted, accent (0xFF753BBD), record (0xFFF26A1B), phosphor (0xFFC9B6FF), glassTop, glassBottom, clipLilac, clipIce, clipPeach, clipGreen, stepOn, stepOff, pcbTrace, pcbCopper, int pcbSeed`; `static MusianPalette of(MusianThemeId)`; `ThemeData musianTheme(MusianThemeId)`. `settingsProvider` (Riverpod `Notifier<MusianSettings>`) with `themeId` (default `labWhite`), `glassIntensity` (0..1, default 1.0), `stretchSamplesToBpm` (default `true`, spec §10), and `setTheme`, `setGlassIntensity`.

- [ ] **Step 1: Tests:** display names exact; `MusianPalette.of(labWhite).base == Color(0xFFF4F4F6)`; `of(smoke).base == Color(0xFF16161C)` and `panel == Color(0xFF2A2A30)`; accent/record/phosphor equal across themes; pcbSeed differs between themes; settings defaults (`labWhite`, `1.0`, `true`); `setGlassIntensity(1.7)` clamps to 1.0 and `-1` to 0.0.
- [ ] **Step 2:** run → FAIL. **Step 3:** implement (Lab White and Smoke values from mockup v4 CSS `.a` / `.bth`). **Step 4:** run → PASS. **Step 5:** commit `feat(app): Lab White and Smoke theme tokens`.

### Task 4: Glass chrome and procedural PCB

**Files:** Create `app/lib/ui/chrome/pcb_painter.dart`, `app/lib/ui/chrome/glass_panel.dart`. Test `app/test/chrome_test.dart`.

**Interfaces:**
- Produces: `class PcbLayout { final List<List<Offset>> traces; final List<Offset> vias; final List<Rect> chips; }`, `PcbLayout generatePcb(Size size, int seed)` (pure, deterministic; grid 12 px; ~70 traces of 2–6 segments turning ±45°; 9 chips); `class PcbBackground extends StatelessWidget` (paints a cached `ui.Picture` per size+seed+palette); `class GlassPanel extends StatelessWidget({required Widget child, BorderRadius radius})` reading palette + `glassIntensity` (BackdropFilter σ = 3·intensity, saturation matrix 2.2, gradient glassTop→glassBottom, 1 px top highlight, inner dark edge; intensity 0 = opaque gradient, no BackdropFilter).

- [ ] **Step 1: Tests:** same size+seed → identical layout; different seed → different traces; every trace segment's angle is a multiple of 45°; all points inside `size` bounds (±1 grid); layout for 2400×1400 is not a periodic tile (first and second halves differ); `GlassPanel` at intensity 0 contains no `BackdropFilter`, at 1 contains exactly one.
- [ ] **Step 2:** run → FAIL. **Step 3:** implement (algorithm from mockup v4 `drawPCB`, using a seeded PRNG of our own — `math.Random(seed)` is fine). **Step 4:** PASS. **Step 5:** commit `feat(app): glass chrome and procedural circuit board`.

### Task 5: Flat knob

**Files:** Create `app/lib/ui/controls/knob.dart`. Test `app/test/knob_test.dart`.

**Interfaces:**
- Produces: `enum KnobColor { yellow, orange, purple, white }`; `class Knob extends StatelessWidget({required double value, required ValueChanged<double> onChanged, double min = 0, double max = 1, double defaultValue = 0.5, KnobColor color = KnobColor.white, String? label, double size = 28})`. Vertical drag: 200 px = full range (Shift = fine ×0.1); double-tap → `defaultValue`; scroll wheel ±2 %. Indicator angle −135°..+135°. Painted flat: radial gradient (highlight at 35%/30%), dark indicator line, soft shadow; no side band.

- [ ] **Step 1: Tests:** drag up 100 px from 0.5 → 1.0; drag further → stays 1.0 (clamp); drag down 300 px → 0.0; double-tap → defaultValue; label text rendered when given; `Knob.angleFor(0)== -135°`, `angleFor(1)== 135°` (static helper).
- [ ] **Step 2–4:** FAIL → implement → PASS. **Step 5:** commit `feat(app): flat top-down knob control`.

### Task 6: Internal window manager

**Files:** Create `app/lib/ui/windows/window_manager.dart`, `app/lib/ui/windows/internal_window.dart`. Test `app/test/window_manager_test.dart`.

**Interfaces:**
- Produces: `enum WindowKind { channelRack, pianoRoll, mixer }`; `class WindowState { WindowKind kind; Rect rect; bool minimized; bool maximized; }`; `windowManagerProvider` (`Notifier<List<WindowState>>`, list order = z-order, last on top) with `open(WindowKind)` (opens or brings to front; default rects: channelRack 560×220, pianoRoll 720×420, mixer 900×360), `toggle(WindowKind)` (FL behaviour: F-key on a top window closes it, otherwise opens/fronts), `close`, `focus`, `move(kind, Offset delta, Size workspace)`, `resize(kind, Size, Size workspace)` (min 240×140), `toggleMaximize`, `minimize`. `move` clamps so at least 40 px of the title bar stays inside `workspace`. `class InternalWindow extends StatelessWidget({required WindowKind kind, required String title, required Widget child})`: title bar = `GlassPanel`, body opaque `palette.content`, open/close animated with a spring (bounce 0.1, 0.35 s), drag on title bar, resize handle bottom-right.

- [ ] **Step 1: Tests:** `open` twice keeps one instance and moves it last; `toggle` on the top window removes it; `toggle` on a covered window fronts it; `move` far off-screen clamps (title bar ≥40 px visible); `resize` below minimum clamps to 240×140; `toggleMaximize` sets rect to workspace and restores the previous rect.
- [ ] **Step 2–4:** FAIL → implement → PASS. **Step 5:** commit `feat(app): internal floating window manager`.

### Task 7: Desktop shell (menu, toolbar, browser, playlist) and FL shortcuts

**Files:** Create `app/lib/ui/shell/{menu_bar,toolbar,browser_panel,playlist,desktop_shell}.dart`; modify `app/lib/main.dart`, `app/lib/ui/widgets/waveform.dart`; delete mobile screens (`home_screen.dart`, `timeline_screen.dart`, `widgets/track_lane.dart`, `widgets/transport_bar.dart`) and their tests, keeping `lifecycle_guard.dart`, engine and state code. Tests `app/test/shell_test.dart`, `app/test/waveform_test.dart`.

**Interfaces:**
- Consumes: Tasks 3–6, existing `projectProvider`/`EngineApi` (play, stop, setBpm, loadClip, clipPeaks).
- Produces: `DesktopShell` (root widget). `List<WaveColumn> waveColumns(Float32List minMax, int width)` in `waveform.dart` with `class WaveColumn { double peak; double rms; }` (peak = max(|min|,|max|), rms approximated from the bin, both 0..1).

Layout (mockup v4): `PcbBackground` behind everything; glass `MenuBar` (MUSIAN wordmark text, Arquivo, Editar, Adicionar, Patterns, Ver, Opções, Ferramentas, Ajuda — Opções holds the theme switch Lab White/Smoke, glass intensity and "Ajustar samples ao BPM do projeto"); glass `Toolbar` (PAT/SONG pill, play white/purple, stop, record orange, CRT visor `m:ss:cc` + BPM, knobs VOL/PITCH/SWING, Metrônomo pill, Pattern pill, master meter, CPU pill); `BrowserPanel` left 210 px (Projeto atual, Packs folder tree from a user-chosen folder, click a WAV to add it to the playlist); `Playlist` (ruler, lanes, clips colored by palette, mirrored waveform, playhead). VOL/PITCH/SWING hold UI state only in this plan (engine wiring in a later plan); VOL is displayed but not yet applied — note it in the report.

Shortcuts: Space play/stop, F5 focus playlist, F6 toggle Channel Rack, F7 toggle Piano Roll, F9 toggle Mixer, Ctrl+O import audio. Window bodies are placeholders ("em breve") in this plan.

- [ ] **Step 1: Tests:** `waveColumns` — silent input → all peaks 0; full-scale ±1 → peak 1; louder bin → taller peak than a quieter bin; output length == width. Shell (FakeEngine): renders menu labels; F6 opens "Channel Rack" window, F6 again closes it; Space calls `play` then `stop`; switching theme to Smoke changes the scaffold background to `0xFF16161C`; knobs labelled VOL, PITCH, SWING present.
- [ ] **Step 2–4:** FAIL → implement → PASS; `flutter analyze` clean.
- [ ] **Step 5: Manual check** with `flutter run -d windows`: compare against mockup v4 in both themes; screenshot each into the task report.
- [ ] **Step 6:** commit `feat(app): FL-style desktop shell in Lab White and Smoke`.
