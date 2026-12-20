# Musian 15 — Audio editor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An editor window for audio (FL's Edison basics, §15): open any audio clip or sampler channel's sample, see its waveform, select a region with the mouse, play it, and apply Cortar (trim to selection), Apagar (delete selection), Silenciar, Normalizar, Fade in, Fade out, Inverter (reverse), Ganho (dB), with undo inside the editor; "Aplicar" writes a new sample file and repoints only that clip/channel (others using the same file are untouched — FL's audio clip "make unique" behaviour).

**Architecture:** Engine: an `EditBuffer` object per open editor (`musian_edit_open(path)` → handle) holds the decoded float samples at the file's own rate on the control thread; operations run on the control thread (never the audio thread) and are pure functions over the buffer `[from,to)` frames; an edit stack (bounded, 32 steps or 512 MB, oldest dropped) gives undo/redo; peaks for drawing come from `musian_edit_peaks(handle, from, to, bins)`; preview plays the buffer (or selection) through a dedicated preview voice on Master, published as an immutable snapshot like samples; `musian_edit_save(handle, path)` writes a float-32 WAV atomically. App: `AudioEditorWindow` (WindowKind.audioEditor), opened from the audio clip menu "Editar áudio…" and the sampler channel menu; on Aplicar the app saves `<projeto>/Edições/<nome>_ed<n>.wav` (or Documents\Musian\Edições when unsaved), loads it as a new sample and points the clip/channel at it as one undoable Playlist/Channel Rack step; saved projects bundle it like any sample.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §15 (Edison: cortar, normalizar, fade, reverse).

## Global Constraints

- Selection: drag on the waveform; Shift+drag extends; double-click selects all; no selection = whole file for Normalizar/Inverter/Ganho/Fade (fade then spans the whole file), and Cortar/Apagar/Silenciar disabled. Zoom with Ctrl+wheel around the mouse, scroll with wheel; time ruler in seconds and bars (project BPM).
- Ops (exact): Normalizar → peak to 0 dBFS (−0.1 dB ceiling) on the selection; Fade in/out → equal-power (sin/cos) curve over the selection; Inverter → reverse frames in the selection; Ganho → dialog-free inline field −24..+24 dB, clipping allowed and shown red; Silenciar → zeros; Apagar → remove frames (file gets shorter); Cortar → keep only selection. All ops apply 2 ms equal-power crossfades at selection edges for Apagar/Silenciar/Cortar boundaries to avoid clicks.
- Undo/redo inside the editor (Ctrl+Z / Ctrl+Y while the editor has focus) independent of the project history; closing the editor with unapplied changes asks "Aplicar alterações?" (Aplicar / Descartar / Cancelar) in a Musian-styled panel.
- Preview: Espaço plays from the cursor (or the selection, looping if "Loop" on); stops the song transport while previewing; preview goes to Master at unity.
- Aplicar: new file name never overwrites; the original file is never modified; project undo restores the previous sample on that clip/channel; clip keeps its start/length in ticks, length clamped to the new file length if shorter; stretch settings preserved.
- Max file 30 min stereo in the editor (else hint "Arquivo longo demais para o editor"). Ops on 10-min stereo complete < 1 s (bounded, no audio-thread work).
- Desktop look, both themes, waveform in purple tones, hints in Portuguese; no GUI automation for checks; never push unless asked.

## Review Focus

1. Undo after Apagar restores exact samples (bit-identical).
2. Fades and Normalizar on a mono vs stereo file treat channels together (same gain both channels).
3. Applying an edit to one clip doesn't change other clips/channels that shared the original sample.
4. Apagar/Cortar to a very short selection (1 frame) and selection at file edges don't crash or produce NaN.
5. Editor open while the project is closed/opened (New/Open) closes cleanly and frees the buffer.

---

### Task 1: Engine edit buffer, ops, peaks, preview, save

**Files:** create `engine/src/edit/edit_buffer.{h,cpp}` (+ ops), modify `engine/src/engine.{h,cpp}` (preview voice), C API header + impl, CMakeLists. Tests `engine/tests/edit_test.cpp`.

**Interfaces (C API):** `int musian_edit_open(MusianEngine*, const char* pathUtf8)` → handle > 0, −1 unreadable, −2 too long; `int musian_edit_close(…, int h)`; `int64 musian_edit_length(…, int h)`; `int musian_edit_info(…, int h, int* rate, int* channels)`; `int musian_edit_peaks(…, int h, int64 from, int64 to, float* outMinMax, int bins)` (per channel interleaved min,max); `int musian_edit_apply(…, int h, int op, int64 from, int64 to, float param)` with ops 0 normalize,1 fade in,2 fade out,3 reverse,4 gain dB,5 silence,6 delete,7 crop → 0 / −1 bad range / −3 too long; `int musian_edit_undo(…, int h)`, `int musian_edit_redo(…, int h)`, `int musian_edit_can_undo/redo(…, int h)`; `int musian_edit_preview(…, int h, int64 from, int64 to, int loop)`, `int musian_edit_preview_stop(…)`, `int64 musian_edit_preview_pos(…)`; `int musian_edit_save(…, int h, const char* pathUtf8)`.

- [ ] Step 1 (RED): open WAV/FLAC/MP3 fixtures (mono, stereo, 44.1/48 k) → info/length right; peaks bins correct on a known waveform; each op's math on synthetic buffers (normalize peak −0.1 dB both channels same gain; equal-power fades endpoints 0/1 and midpoint −3 dB; reverse; gain; silence with 2 ms edge crossfades; delete shortens by exact frames with crossfade; crop); undo/redo bit-identical incl. after delete/crop; undo stack bounded (33rd edit drops oldest); 1-frame selection and edge selections safe, no NaN; bad ranges refused; too-long file refused; save → reopen equals buffer (float 32), atomic; preview renders the selection on Master and loops; preview stops transport; close frees memory; 10-min stereo normalize < 1 s.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`). Step 5: commit `feat(engine): audio edit buffer, operations and preview`.

### Task 2: App audio editor window

**Files:** create `app/lib/ui/audio_editor/audio_editor_window.dart`, `waveform_view.dart`, `app/lib/state/audio_editor.dart`; modify window manager (WindowKind.audioEditor), Playlist audio clip menu ("Editar áudio…"), Channel Rack sampler menu ("Editar áudio…"), engine bindings + FakeEngine, project_state / channel_rack (repoint sample as undoable command), project_file reset (close editors), shortcuts while editor focused (Espaço, Ctrl+Z/Y, Delete = Apagar, Ctrl+A = all). Tests `app/test/audio_editor_test.dart`.

- [ ] Step 1 (RED, FakeEngine): menu opens editor with the clip's file; selection drag/Shift-extend/double-click all; zoom/scroll math; each toolbar button calls edit_apply with the selection (or whole file) and disabled states per constraints; Ganho field range; editor undo/redo independent of project history; Espaço preview from cursor/selection with loop; close with changes → Aplicar/Descartar/Cancelar; Aplicar saves `<proj>/Edições/<nome>_ed<n>.wav` (no overwrite), loads sample, repoints only that clip (other clip sharing the file unchanged), clip length clamped, one project undo step restores; same for a sampler channel; New/Open closes editors and frees handles; too-long hint.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): audio editor window`.
