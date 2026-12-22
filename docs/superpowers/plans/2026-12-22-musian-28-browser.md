# Musian 28 — Browser and Plugin Picker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** The Browser (Alt+F8) and Plugin Picker (F8) of guide §6 and §20: find, hear and drag samples, instruments, effects, presets and parts of the project.

**Architecture:** `app/lib/state/browser.dart` (tree model, search, favourites) and `app/lib/ui/browser/*` replace `browser_panel.dart`. Folder reading runs off the UI isolate and is cached. One new engine feature: previewing any audio file. App settings that outlive a project go to `app/lib/state/app_settings.dart` (one JSON in the app-support folder, atomic writes, unknown keys kept), which plan 29 will reuse.

Decisions:
- **Preview:** click a sample to hear it (through Master's level but not its effects, never in an export); click again or Esc stops; a new click replaces the old one with a 5 ms fade. Volume knob and "Ouvir ao clicar" switch in the footer, with the waveform, length and sample rate of the selected file. API: `musian_preview_file(e, path, gain)`, `musian_preview_file_stop`, `musian_preview_file_pos`; loads on a worker, a newer request cancels an older one, long files start fast (stream or decode progressively; no 200 MB wait).
- A plain click no longer creates a Playlist lane. Double click or Enter adds to the Channel Rack; dragging decides the rest: rack (new channel), a channel row (replace its sample), Playlist (audio clip at the drop position, snapped, on the track under the mouse), a Mixer slot (effect or effect preset).
- **Tabs:** Tudo, Projeto, Plugins, Biblioteca, Favoritos. Tree: Projeto atual (patterns, canais, efeitos por insert, automações, samples, Histórico with click to undo/redo to that point), Plugins (Instrumentos, Efeitos by category), Presets (the folders of plan 23: `<Documents>/Musian/Presets/<Efeitos|Instrumentos|Mixer>/<type>/<name>.musianpreset`, listed read-only here), Packs (several folders of the user, remembered), Gravações, Projetos, Modelos, Cópias automáticas.
- **Search** as you type over names in all folders (diacritics and case ignored), capped at 500 results, never blocking the UI with 50,000 files. Favourites (star) and tags are stored by path in the settings.
- **Plugin catalogue** `app/lib/state/plugin_catalog.dart`: entries (stable id, name, category, instrument or effect, add/insert action) built from `kFxTypes`, the Sampler, Musian Synth and Layer. Plan 24 adds instruments and plan 23 presets; integration wires them, so keep the catalogue open for additions.
- MIDI files in the tree: double click imports with the existing importer; no preview yet.

## Global Constraints

- Projects saved before this plan load and sound exactly as before (golden renders bit-identical when no new feature is used). Unknown or missing optional fields fall back to defaults. Do NOT bump the document format version: the integration step does it once for the whole wave.
- Audio thread: no allocation, locks or I/O; lock-free snapshots and SPSC queues as today. Export == realtime, independent of block size and of what played before; beginExport/endExport must cover any new state.
- Every edit is one undo step (also when a drag is interrupted: window closed, undo, target removed), marks the project dirty, and survives save, autosave, recovery and templates.
- Never use the names Image-Line, Fruity, FPC, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars, tooltips with ripples); Lab White and Smoke themes; flat circular knobs (VOL yellow, PITCH purple, SWING orange, others purple); Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push. Do not commit generated plugin files.
- Three branches run in parallel (23 mixer-extras, 24 instruments, 28 browser): keep edits to shared files minimal and additive. Reserved automation kinds: 23 uses 15-19, 24 uses 20-24.
- Scratch files only in your own scratchpad subfolder, absolute paths, private TMP/TEMP for tests.

## Review Focus

1. A folder on a disconnected or very slow drive, 50,000 files, folders without permission, names with accents, junction loops: the UI never freezes.
2. Fast clicking through samples while a song plays and while exporting or recording: no clicks, no leaked buffers, preview never in the export or the take.
3. Drops: outside a target, on a locked track, during playback, from Explorer as today, while a window is over the Playlist; each one undo step.
4. "Histórico" jumps across an undo that is still loading audio (see History's pending rules).
5. Settings file damaged, read-only or from a newer version: the app starts with defaults and does not destroy it.

### Task 1: Engine preview

**Files:** create engine/src/core/file_preview.{h,cpp}, engine/tests/file_preview_test.cpp; modify engine.{h,cpp}, engine_c_api.cpp, musian_engine.h, CMakeLists.txt.

- [ ] RED: plays WAV/FLAC/MP3 at the right pitch and level, replace/stop fades, stale requests dropped, bad file reported, nothing in exports or recordings, audible with the transport stopped, destroy while loading.
- [ ] Implement → GREEN (full ctest, MSVC). Commit `feat(engine): audio file preview`.

### Task 2: App

**Files:** create app/lib/state/{app_settings,browser,plugin_catalog}.dart, app/lib/ui/browser/{browser_panel,browser_tree,preview_footer,plugin_picker}.dart; modify desktop_shell.dart (F8, Alt+F8, drop targets), menu_bar.dart, channel_row.dart, playlist grid, fx_slots.dart (drop target only), engine bindings; remove the old browser_panel.dart; test app/test/{app_settings,browser,plugin_picker}_test.dart.

- [ ] RED then implement in small commits. Browser: width resizable and remembered, keyboard (arrows, Enter, letters), hints, PCB background as today, right-click menu (Ouvir, Adicionar ao Channel Rack, Adicionar à Playlist, Favorito, Mostrar no Explorer, Copiar caminho). Plugin Picker: glass overlay with a grid of all plugins by category, search field focused at once, click adds (instrument → rack, effect → first free slot of the selected insert), drag to a target, Esc closes.
- [ ] GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commits `feat(app): …`.
