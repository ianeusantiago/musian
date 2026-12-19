# Musian 12 — Export (Ctrl+R) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Export the song (or the current pattern) to WAV like FL's Ctrl+R: 16/24-bit integer or 32-bit float, stereo or mono, with tail handling and an option to write one WAV per Mixer insert ("split mixer tracks"), with progress and cancel.

**Architecture:** Engine: an export job renders faster than real time on a worker thread owned by the engine (`ExportJob`), using the same `renderBlock` path as the device but on a separate offline engine state: the device is paused (output silence, transport stopped) for the duration, the engine is seeked to the range start, rendered block by block into the master bus (and, when split, each insert's post-fader output is captured into its own stream), then the previous transport position is restored. WAV writing (RIFF/WAVE, PCM 16/24 with TPDF dither for integer formats, IEEE float 32; WAVE_FORMAT_EXTENSIBLE for > 2 ch not needed) happens on that worker thread, never on the audio thread. Progress (0..1) and state are polled through atomics; cancel deletes partial files. App: "Exportar…" in Arquivo menu + Ctrl+R opens a desktop-styled Export window (Musian window, not a Material dialog) with options, a Save-as picker (`.wav`), a progress bar and Cancel.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §23.2 (Exportar).

## Global Constraints

- Formats: WAV 16-bit int (TPDF dither, default), 24-bit int (TPDF dither), 32-bit float (no dither). Sample rate = project/device rate. Stereo (default) or mono (L+R)/2. MP3/OGG/FLAC are out of scope (later plan).
- Range: "Música" (SONG: from 0 to the end of the last clip, default when the Playlist has clips) or "Pattern" (current pattern, one pass of its length; default when the Playlist is empty).
- Tail: "Deixar o som acabar" (default: render until output stays below −90 dBFS for 200 ms, max 10 s after the range end), "Cortar" (stop exactly at range end).
- Split mixer tracks: when on, writes `<nome>_Master.wav` plus `<nome>_<Insert name>.wav` for every insert that produced any non-silent sample (post-fader, pre-Master), all the same length; file names sanitised.
- Export never blocks the UI thread; the live device outputs silence and the transport is stopped during export, then restored (position, PAT/SONG mode). Metronome is never rendered.
- Progress 0..100 % shown with a bar; Cancel stops within one block and deletes partial files; on success hint "Exportado: <arquivo>"; on error hint in Portuguese and partial files deleted. Writing is atomic (`.tmp` then rename).
- Rendered output must be bit-identical between two exports of the same project (deterministic: no random seeds except dither with a fixed seed per export).
- Ctrl+R opens the Export window (FL shortcut); Arquivo → "Exportar…". Last used options remembered for the session.
- Desktop look only, both themes, flat controls; no GUI automation for checks (ask the user). Never push unless asked.

## Review Focus

1. Export of a project with synth + sampler channels, pattern clips, audio clips, effects, sends/sidechain equals what plays live (same blocks, same routing).
2. Tail detection with Delay/Reverb on Master stops after the decay, never before range end, never beyond 10 s.
3. Cancel mid-export leaves no files and the live engine resumes playing normally afterwards.
4. 24-bit / 16-bit clipping: samples > 1.0 clip to full scale (no wrap-around).
5. Very long song (10 min) exports with bounded memory (streaming to disk, not whole-song buffers).

---

### Task 1: Engine export job and WAV writer

**Files:** create `engine/src/io/wav_writer.{h,cpp}`, `engine/src/export/export_job.{h,cpp}`; modify `engine/src/engine.{h,cpp}` (pause/offline state handover, insert taps for split), mixer (post-fader per-insert tap buffers), C API header + implementation, CMakeLists. Tests `engine/tests/export_test.cpp`, `wav_writer_test.cpp`.

**Interfaces (C API):** `int musian_export_start(musian_engine*, const char* pathUtf8, int format /*0=16,1=24,2=32f*/, int channels /*1|2*/, int range /*0 song,1 pattern*/, int tail /*0 leave,1 cut*/, int split)` → 0 / −1 bad args / −2 already exporting / −3 I/O; `float musian_export_progress(musian_engine*)`; `int musian_export_state(musian_engine*)` (0 idle, 1 running, 2 done, 3 cancelled, 4 error); `int musian_export_cancel(musian_engine*)`; `int musian_export_files(musian_engine*, char* buf, int bufLen)` (newline-separated written paths). Document exact semantics in the report.

- [ ] Step 1 (RED): WAV header fields correct for each format (parse back); 16/24-bit values round-trip within dither LSB and clip at full scale (no wrap); 32f exact; mono = (L+R)/2; export of a pattern with a sine synth note equals `renderOffline` output of the same range; SONG range end = last clip end; tail leave stops after decay (Delay on Master) and ≤ 10 s; tail cut exact length; split writes Master + only non-silent inserts with equal lengths, sum of insert files ≈ Master when all inserts go straight to Master with unity faders; cancel deletes files and state=3; second export while running → −2; transport position/mode restored after export and live render continues; determinism (two exports byte-identical); 10-min render memory bounded (no buffer proportional to song length — assert via a size counter or structure).
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): offline WAV export with split mixer tracks`.

### Task 2: App Export window

**Files:** create `app/lib/ui/export/export_window.dart`, `app/lib/state/export.dart`; modify `app/lib/engine/*` (FFI, EngineApi, FakeEngine), `app/lib/ui/shell/menu_bar.dart` (Arquivo → Exportar…, shortcut Ctrl+R), window manager (WindowKind.export), desktop_shell shortcuts, file picker provider (save `.wav`). Tests `app/test/export_test.dart`.

- [ ] Step 1 (RED, FakeEngine): Ctrl+R and the menu open the Export window; defaults (WAV 16-bit, Estéreo, range by Playlist content, Deixar o som acabar, split off); "Exportar" opens the save picker with the project name + `.wav`; engine export_start gets the chosen options and path; progress bar follows polled progress; Cancel calls export_cancel and shows "Exportação cancelada"; success hint lists the file (or "N arquivos" when split); error state hint; window controls disabled while running; options remembered when reopened; Ctrl+R while exporting just focuses the window.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): export window (Ctrl+R)`.
