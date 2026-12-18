# Musian 05 — Piano Roll Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Piano Roll (F7) for the selected Channel Rack channel: notes with pitch, start, length and velocity, played by the sampler at the right pitch and cut at note end; Draw/Paint/Delete/Mute/Slice/Select tools, snap, velocity panel, transpose with arrows, duplicate, undo; the channel row shows a mini piano-roll preview instead of steps when it has notes.

**Architecture:** Engine pattern snapshot gains a per-channel note list (sorted by start, preallocated per publish). The audio thread triggers notes like steps but resamples the channel's buffer by `2^((pitch − root)/12)` (root C5 = MIDI 72, FL default) with linear interpolation, applies velocity gain, and starts a 10 ms release at the note end. Dart owns note models in `channelRackProvider`, edits are `EditCommand`s, and the window renders keyboard, grid and velocity lane.

**Tech Stack:** C++20 engine (googletest), Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (§2 FL look, §7). FL reference: docs/reference/FL_Studio_2026_guia_completo.md §8.1–8.3.

## Global Constraints

- Desktop look only (no Material ripples/dialogs/snackbars/dropdowns; desktop menus; hints via `hintProvider` in Portuguese); colors from `MusianPalette`; themes **Lab White** and **Smoke**; notes drawn in the accent color, muted notes at 40% opacity, velocity tints the note (lighter = softer, like FL).
- Time unit: ticks, PPQ 96; pattern length in steps (1 step = 24 ticks); notes beyond the pattern length are kept but not played.
- Pitch: MIDI 0–127; keyboard range C0–B10 displayed as FL names (C5 = MIDI 72 = root). Velocity 0–1 (default 0.78, FL's 100/128). Min note length 1 tick.
- Sampler pitch: resample with linear interpolation; note-off release 10 ms; voice cap 32 shared with steps; no allocation/locks/I/O on the audio thread.
- Shortcuts inside the Piano Roll window (only when it has focus; ignored while an EditableText has focus): P Draw, B Paint, D Delete, T Mute, C Slice, E Select; ↑/↓ semitone, Ctrl+↑/↓ octave on the selection; Ctrl+A select all; Ctrl+B duplicate selection after its end; Delete removes selection; Ctrl+Z/Ctrl+Y via the existing history; Alt held disables snap; Ctrl+wheel horizontal zoom, plain wheel vertical scroll (by keys), Shift+wheel horizontal.
- Draw tool: click empty = new note of the last-used length (default 1 step), drag body = move (snapped), drag right edge = resize, right-click = delete. Paint: drag paints notes of last length across the row. Slice: click cuts the note at the snapped position.
- Never push unless the user asks.

## Review Focus

1. Note shorter than one audio block or ending exactly at the pattern wrap → plays and releases once, no stuck voice.
2. Pitch far from root (MIDI 0 or 127) → no out-of-bounds read; very high ratio stops at buffer end.
3. Transposing the selection past 0 or 127 → whole move rejected (hint), model unchanged.
4. Deleting a channel with the Piano Roll open on it → window shows empty state, no crash.
5. Undo of a note resize/move after the channel was deleted and restored → applies to the restored channel (resolve() alias).

---

### Task 1: Engine — notes, pitched sampler voices, note-off

**Files:** Modify `engine/src/core/sequencer.{h,cpp}`, `engine/src/core/sampler.{h,cpp}`, `engine/src/engine.{h,cpp}`, `engine/src/engine_c_api.cpp`, `engine/include/musian/musian_engine.h`; tests `engine/tests/notes_test.cpp` (add to CMake).

**Interfaces (C API; 0 ok / negative error):**
- `int musian_set_channel_notes(MusianEngine*, int ch, const int32_t* start_ticks, const int32_t* length_ticks, const uint8_t* pitches, const float* velocities, const uint8_t* muted, int count);` replaces the channel's notes (count 0..4096; length ≥ 1; pitch ≤ 127; velocity 0..1; else −1, nothing changed).
- `int musian_preview_note(MusianEngine*, int ch, int pitch, float velocity);` (one-shot, for clicking the keyboard / drawing).

- [ ] Step 1: tests — `NoteTriggersAtTick` (120 BPM, 48 kHz, note at tick 96 → onset at frame 24000 ±1); `PitchOctaveUpHalvesPeriod` (sine sample root 72, note 84 → dominant frequency ×2 ±2%); `NoteOffReleases` (note length 24 ticks → energy ≤ −60 dB from end + 10 ms); `MutedNoteSilent`; `VelocityScalesGain` (0.5 → peak ×0.5 ±1%); `ExtremePitchSafe` (pitch 0 and 127, no crash, high ratio stops at buffer end); `ShortNoteAtWrap` (note at the last tick of the pattern, length 1 → one onset, voice ends); `StepsAndNotesCoexist`; `RejectsInvalidNotes`; `PreviewNotePlays`.
- [ ] Step 2: run → FAIL. Step 3: implement. Step 4: ctest all PASS. Step 5: commit `feat(engine): piano roll notes with pitched sampler voices`.

### Task 2: App — notes model + Piano Roll window

**Files:** Create `app/lib/state/notes.dart` (NoteModel {id, start, length, pitch, velocity, muted}; note commands), `app/lib/state/piano_roll_view.dart` (tool, snap, zoom, scroll, selection, lastLength), `app/lib/ui/piano_roll/{piano_roll.dart,keyboard.dart,note_grid.dart,velocity_lane.dart,tool_strip.dart}`; modify `app/lib/state/channel_rack.dart` (ChannelModel gains `notes`; `setNotes` pushes to engine), `app/lib/engine/*` + `app/test/fake_engine.dart` (setChannelNotes, previewNote), `app/lib/ui/shell/desktop_shell.dart` (replace the F7 placeholder; opens for the selected channel, title "Piano Roll – <canal>"), `app/lib/ui/channel_rack/channel_row.dart` (mini preview of notes instead of steps when notes exist; the channel right-click menu gets "Piano Roll"). Tests `app/test/piano_roll_test.dart`.

Reuse the playlist's snap helpers (`app/lib/state/playlist_view.dart`: Snap, snapFrame logic, `snapBypassed`) in tick units; reuse the playlist ToolStrip look.

- [ ] Step 1: tests — F7 with a selected channel opens "Piano Roll – kick"; with no channel shows the hint "Selecione um canal"; Draw click at C5 bar 1 beat 2 creates note (start 96, pitch 72, length 24) and engine setChannelNotes gets it; drag body moves by snap; drag right edge resizes; right-click deletes; Paint drag over 4 steps creates 4 notes; Slice splits a 96-tick note at 48 into 48+48; Mute toggles muted (40% opacity); Select rubber band + ↑ moves +1, Ctrl+↑ +12; transpose past 127 rejected with hint; Ctrl+B duplicates after the selection end; velocity lane drag sets velocity 0.5 on a note; clicking the keyboard calls previewNote; Ctrl+Z undoes each of these in the engine; deleting the channel while open shows the empty state; channel row shows the notes preview when notes exist.
- [ ] Step 2–4: FAIL → implement → PASS (analyze clean). Step 5: commit `feat(app): FL-style piano roll`.

### Task 3: Manual check + polish

- [ ] Build, run, add a channel from a generated tone (scratchpad WAV), open the Piano Roll, draw a short melody, change velocities, play in PAT mode; screenshots in Lab White and Smoke; fix visual mismatches (keyboard black/white keys, note labels like FL "C5", grid shading per beat/bar). Commit `fix(app): piano roll polish` if anything changed.
