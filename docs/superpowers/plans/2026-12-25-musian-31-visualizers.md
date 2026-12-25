# Musian 31 — Visualizers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** See the sound: oscilloscope, spectrum, spectrogram, stereo scope and loudness on the Master or any insert, the toolbar output panel, CPU monitor and a big clock (guide §5.4, §21).

**Architecture:** One engine tap: a lock-free ring of post-fader stereo samples for up to 4 watched inserts, written by the audio thread and read by Dart in blocks; when nobody watches it costs nothing. Analysis (FFT, loudness) runs in the engine on the caller's thread, not on the audio thread. Painting is CustomPainter with one shared ticker that stops when nothing is visible.

Decisions:
- **Engine API:** `musian_scope_watch(e, insert, on)`, `musian_scope_read(e, insert, int64_t* pos, float* lr, int frames)`, `musian_scope_spectrum(e, insert, float* db, int bins, int fft_size)` (Hann, 2048/4096/8192, log-spaced bins 20 Hz–20 kHz), `musian_loudness(e, insert, MusianLoudness*)` (momentary, short-term, integrated LUFS per ITU-R BS.1770-4 with gating, true peak 4x), `musian_cpu_load` (part of the block time, average and peak) and per insert and channel load for the monitor.
- **Effect "Visualizador"** (id 17, category Análise, sound untouched bit for bit): inserted in a slot it shows the signal at that point of the chain. Views: Onda (time 5 ms–2 s, trigger on rising zero), Espectro (peak hold, slope 0/3/4.5 dB per octave), Espectrograma (purple scale, scrolling), Estéreo (vectorscope with correlation), Níveis (peak, RMS, LUFS, true peak, Reiniciar). View and options are saved in the effect's params and presets.
- **Toolbar output panel:** beside the master meter, click switches Onda / Espectro / off; right-click has the same choices. The peak turns red on clipping and stays until clicked.
- **CPU:** small number in the toolbar (% of block time, red above 85 %, "falhas" count of late blocks); double click opens "Monitor de desempenho": table of channels, inserts and effects ordered by cost.
- **Relógio grande:** window with Compasso:Tempo:Tick or Min:Seg:Centésimo, resizable text; the toolbar time display gets the same choice by click.
- **Cenas:** a full-window visual that reacts to the music (3 scenes: Líquido, Placa, Anéis; purple/white, Liquid Glass look, shaders or CustomPainter), F11-free: opened from its menu entry, Esc closes. No video export in this plan.
- Colours follow both themes; never the Nitrous "N" logo.

## Global Constraints

- Projects saved before this plan load and sound exactly as before (golden renders bit-identical when no new feature is used). Unknown or missing optional fields fall back to defaults. Do NOT bump the document format version (3): the integration step decides once for the whole wave.
- Audio thread: no allocation, locks or I/O; lock-free snapshots and SPSC queues as today. Export == realtime, independent of block size and of what played before; beginExport/endExport must cover any new state.
- Every project edit is one undo step (also when a drag is interrupted), marks the project dirty, and survives save, autosave, recovery and templates. Program settings live in app_settings.dart, never in the project or its undo.
- Never use the names Image-Line, Fruity, FPC, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars, tooltips with ripples); Lab White and Smoke themes; flat circular knobs (VOL yellow, PITCH purple, SWING orange, others purple); Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push. Do not commit generated plugin files.
- Three branches run in parallel (29 settings, 30 midi, 31 visualizers): keep edits to shared files minimal and additive. Owners: 29 menu_bar.dart, settings and the device code; 30 recording.dart and live notes; 31 toolbar.dart's visor and meters. Reserved: automation kinds 25-29 for plan 30; effect id 17 for plan 31.
- Scratch files only in your own scratchpad subfolder, absolute paths, private TMP/TEMP for tests. The disk is almost full (about 15 GB free): one build folder per compiler, delete exports and temp files when done.
- Slow suites: split into independent parts run at the same time, without skipping any test.

## Review Focus

1. Cost: 60 fps with everything open on a 40-channel song; zero cost when closed or minimised.
2. Truth: a −6 dBFS 1 kHz sine reads −6 dB at 1 kHz, a stereo 1 kHz sine at −23 dBFS reads −23 LUFS; mono, opposite-phase and silent signals.
3. Insert moved, deleted from a slot, project replaced or device rate changed while watched.
4. Export and recording while watching: bit-identical output, no late blocks.
5. No audio device, or the engine stopped: panels rest instead of freezing on the last frame.

### Task 1: Engine taps and analysis

**Files:** create engine/src/core/{scope_tap,spectrum,loudness}.{h,cpp}, engine/src/fx/visualizer.{h,cpp}, engine/tests/{scope,loudness}_test.cpp; modify mixer.{h,cpp}, engine.{h,cpp}, engine_c_api.cpp, musian_engine.h, CMakeLists.txt.

- [ ] RED: values above, reader slower or faster than the writer, no tearing, tap off is free, effect is bit-transparent, load measured on a fake clock.
- [ ] GREEN (full ctest, MSVC). Commits `feat(engine): …`.

### Task 2: App

**Files:** create app/lib/state/visuals.dart, app/lib/ui/visuals/{scope,spectrum,spectrogram,stereo,levels,scenes,clock_window,performance_window}.dart, app/lib/ui/fx/visualizer_panel.dart; modify toolbar.dart, effects.dart, plugin_catalog.dart, window manager; test app/test/visuals_test.dart.

- [ ] RED then implement in small commits `feat(app): …`; painters tested on values and with golden-free layout checks in both themes.
- [ ] GREEN (`flutter build windows --debug`, `flutter analyze`, full `flutter test`).
