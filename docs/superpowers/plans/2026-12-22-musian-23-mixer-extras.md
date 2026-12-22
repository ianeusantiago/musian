# Musian 23 — Mixer extras Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** Finish the Mixer of guide §3.1 and §10: more inserts, track delay, EQ width, pre-fader sends, slot menu with presets, layouts, current track, organisation.

**Architecture:** Engine grows inside `Mixer`; the app keeps `InsertModel` immutable and gets small new files instead of growing `insert_strip.dart` and `mixer.dart`.

Decisions:
- **Inserts:** Master + 64 (`kInserts` = 65, `kInsertCount` = 65). No hard-coded 33/32 left anywhere (peaks buffers, FFI, export split, recording). Idle inserts must cost next to nothing: skip silent, unrouted ones.
- **Track delay:** per insert 0..500 ms (stored in ms, applied in whole samples, post-fader before the sends and Master), 10 ms crossfade on change, buffers allocated on the control thread only when first used and handed over lock-free. Export tail and `echoDue` account for it. Automatic latency compensation waits for plan 27.
- **EQ width:** each band gets Q 0.3..8 (default = today's value, so nothing changes); low and high bands stay shelves.
- **Sends:** a send can be pre-fader (level independent of the insert's fader and pan, still gated by mute). Send levels become automatable (kind 15: a = source, b = destination); track delay is not automatable. Kinds 16-19 stay free.
- **Slot presets:** `app/lib/state/preset_store.dart`: JSON files in `<Documents>/Musian/Presets/<Efeitos|Instrumentos|Mixer>/<type name>/<name>.musianpreset` with `{"format":1,"kind":"effect|instrument|mixer","type":"<stable id>","params":[...],...}`. API: `list(kind, type)`, `load(path)`, `save(kind, type, name, data)`, `delete(path)`, `rename(path, name)`; safe file names, atomic writes, unreadable files skipped. Plan 28 lists the same folders. Effect type ids are `fx<number>`.

## Global Constraints

- Projects saved before this plan load and sound exactly as before (golden renders bit-identical when no new feature is used). Unknown or missing optional fields fall back to defaults. Do NOT bump the document format version: the integration step does it once for the whole wave.
- Audio thread: no allocation, locks or I/O; lock-free snapshots and SPSC queues as today. Export == realtime, independent of block size and of what played before; beginExport/endExport must cover any new state.
- Every edit is one undo step (also when a drag is interrupted: window closed, undo, target removed), marks the project dirty, and survives save, autosave, recovery and templates.
- Never use the names Image-Line, Fruity, FPC, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars, tooltips with ripples); Lab White and Smoke themes; flat circular knobs (VOL yellow, PITCH purple, SWING orange, others purple); Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push. Do not commit generated plugin files.
- Three branches run in parallel (23 mixer-extras, 24 instruments, 28 browser): keep edits to shared files minimal and additive. Reserved automation kinds: 23 uses 15-19, 24 uses 20-24.
- Scratch files only in your own scratchpad subfolder, absolute paths, private TMP/TEMP for tests.

## Review Focus

1. 64 inserts with 10 effects on a few and the rest idle: audio-thread time close to today's 32.
2. Changing track delay while audio plays: no click above -40 dBFS; delay plus export keeps the last sound.
3. Pre-fader send into a compressor sidechain with the source muted, soloed, fader at 0.
4. A/B state of a slot while its parameters are automated or being dragged; moving a slot carries its automation and its B state.
5. Moving an insert (Alt+arrows) that has sends, sidechains, recording input, automation, channels routed to it: everything follows, undo restores exactly.

### Task 1: Engine

**Files:** modify engine/src/core/mixer.{h,cpp}, engine.{h,cpp}, engine_c_api.cpp, musian_engine.h, export code; test engine/tests/mixer_extras_test.cpp.

- [ ] RED: 64 inserts, silence skipping (output bit-identical to not skipping), track delay timing/crossfade/export tail, EQ Q response and default bit-identity, pre-fader sends (audio and sidechain), send automation, block-size independence, Review Focus 1-3. New C API calls are additive (`musian_set_insert_delay`, `musian_set_eq_q`, `musian_set_send_pre`, `musian_insert_count`).
- [ ] Implement → GREEN (full ctest, MSVC). Commit `feat(engine): 64 inserts, track delay, EQ width and pre-fader sends`.

### Task 2: App

**Files:** modify app/lib/engine/*, app/lib/state/mixer.dart, app/lib/ui/mixer/*, app/lib/project/document.dart; create app/lib/state/preset_store.dart, app/lib/ui/mixer/slot_menu.dart, app/lib/ui/mixer/mixer_layout.dart and others as needed; test app/test/mixer_extras_test.dart, preset_store_test.dart.

- [ ] RED then implement, in small commits:
  - Strip: clock button for track delay (grey 0, blue when set; drag, wheel, typed ms), arrows for phase and swap as in the guide, mute lock (Shift+click), Alt+click = solo including its routing (sources and destinations).
  - EQ: right-drag or right-click on a band changes its width; the curve uses the engine's formula.
  - Sends: right-click menu on the send knob: Pré-fader, Sidechain, Criar automação, Remover.
  - Slots: reorder by dragging and Shift+wheel; menu: Trocar, Apagar, Renomear, Cor, Copiar, Colar, Restaurar padrão, Presets (save, load, delete), Estado B (compare and copy A→B); the effect window header has previous/next preset arrows. Effect toggle switches get the automation menu.
  - Mixer track preset: save and load a whole insert (EQ, slots, volume, pan, width; not routing).
  - "C" (Atual) column after Master mirroring the selected insert's meter and name. Docks: an insert can be docked left, centre or right (context menu); the centre scrolls.
  - Layouts: Compacto, Largo (today's), Extra grande; Alt+W switches the meters to a waveform; choices are view state saved in the project's optional view section.
  - Organisation: F2/middle click = name + colour + icon; Ctrl+Shift+L routes all channels selected or from the selected one on to consecutive inserts; Alt+Left/Right moves the insert.
- [ ] GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commits `feat(app): …`.
