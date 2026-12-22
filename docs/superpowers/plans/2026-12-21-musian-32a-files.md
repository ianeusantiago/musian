# Musian 32a — Files: MIDI import/export, safe save, autosave, templates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** MIDI file import and export, saving that can never lose the previous file, autosave with recovery, and project templates (guide §23). Compressed audio formats (MP3/OGG/FLAC export, OGG import) stay in plan 32b because they need third-party encoders.

**Architecture:** App only. `midi_file.dart` is a pure Dart Standard MIDI File codec (formats 0/1 read, format 1 written; PPQ rescaled to the app's; running status, tempo, time signature, track names, note-on velocity 0 = off). Import creates one pattern and one Musian Synth channel per MIDI track/channel with notes; export writes one track per channel from the current pattern or the whole song. Saving writes a temp file beside the target, flushes, then replaces it atomically; a cancelled or failed save leaves the old file intact, in project save and in WAV export naming. Autosave: every 5 minutes when dirty and before risky operations, to an app-data folder, last 10 kept, never touching the user's file; on start after an unclean exit, an in-app panel offers recovery. Templates: "Salvar como modelo" and "Novo a partir de modelo", stored in app data.

## Global Constraints

- Existing effects, projects and golden renders stay bit-identical; `.musian` files saved before this plan load unchanged.
- Audio thread: no allocation, locks or I/O; all buffers allocated in prepare(). Export == realtime; output independent of block size.
- Parameters normalised 0..1, mapped to units in the engine and mirrored exactly in app/lib/state/effects.dart; smoothed, no clicks; no NaN/denormals on silence or full-scale input; stable at 44.1/48/96 kHz.
- Never use the names Image-Line, Fruity, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars or ripples); Lab White and Smoke themes; flat circular purple knobs; Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push.
- Runs in parallel with other branches: touch only the files listed; keep edits to shared registries (fx_factory, effects.dart, CMakeLists.txt, musian_engine.h) minimal and additive.
- Do not edit files under app/lib/ui/playlist, app/lib/state/markers.dart, time_edit.dart or history.dart (another branch is changing them). Add no package dependencies.

## Review Focus

1. Malformed or truncated MIDI (bad chunk length, huge delta, missing end-of-track): clear Portuguese message, no crash, project unchanged.
2. Disk full or target locked while saving: old file intact, project still dirty, message shown.
3. MIDI with overlapping same-pitch notes and notes never closed: sensible lengths.
4. Two Musian instances open: autosaves do not overwrite each other, no false recovery prompt for a live instance.
5. Import of a MIDI is one undo step.

### Task 1: MIDI import/export and safe save

**Files:** create app/lib/project/midi_file.dart, app/lib/state/midi_io.dart; modify app/lib/state/project_file.dart, app/lib/state/project_state.dart (import only), the Arquivo menu; test app/test/midi_file_test.dart, app/test/midi_io_test.dart, app/test/project_file_test.dart.

- [ ] RED: byte-exact encode of a small song, decode of handwritten formats 0/1 with running status, round trip of notes/velocity/tempo, malformed inputs, import undo, atomic save with injected failures. Show failing output.
- [ ] Implement → GREEN. Commit `feat(app): MIDI import/export and safe project save`.

### Task 2: Autosave, recovery and templates

**Files:** create app/lib/state/autosave.dart, app/lib/state/templates.dart, app/lib/ui/shell/recovery_panel.dart; modify app start-up and the Arquivo menu; test app/test/autosave_test.dart, app/test/templates_test.dart.

- [ ] RED with fake clock and temp folders: interval, dirty-only, rotation to 10, clean-exit marker, live-instance lock, recovery restores the document as unsaved, templates listed/created/opened as untitled.
- [ ] Implement → GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commit `feat(app): autosave with recovery and project templates`.
