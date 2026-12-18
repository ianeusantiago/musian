# Musian 03 — Playlist editing + transport Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Playlist works like FL Studio's for audio clips — tools (Draw/Select/Slice/Delete/Mute), snap, zoom, move/trim/slice/duplicate/mute clips, loop region on the ruler, undo/redo — and the transport is real: metronome, master volume (VOL knob), Space/L/Ctrl+Space shortcuts.

**Architecture:** Engine gains a metronome (sample-accurate click mixed after the timeline), master volume, and per-clip region/gain/mute edits through the C API. Dart owns the project model and an undo/redo command stack (spec §9); every playlist edit is a command that updates the model and pushes the change to the engine. The Playlist widget is split into ruler, lanes, clip and tool-strip widgets.

**Tech Stack:** C++20 engine (googletest), Flutter 3.50.3 Windows, Riverpod 3, flutter_test.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (§2, §6, §7 step 3, §9 undo/FL scope). FL reference: docs/reference/FL_Studio_2026_guia_completo.md §5.2, §5.3, §9.

## Global Constraints

- Desktop app look only: no Material ripples/dialogs/snackbars; FL-style compact controls; status via `hintProvider`.
- Themes **Lab White** and **Smoke**; colors from `MusianPalette`; glass only on chrome.
- No allocation, locks or I/O on the audio thread.
- Tempo range 10–522 BPM (FL §5.2); existing 20–999 validation is changed to 10–522.
- PPQ 96 ticks per beat; 4/4; 1 step = 1/4 beat; 1 bar = 4 beats.
- Shortcuts (FL §9.1/§5.2): P Draw, E Select, C Slice, D Delete, T Mute; Space play/stop (returns to start); Ctrl+Space pause (keeps position); L toggles PAT/SONG; Ctrl+B duplicate selection; Delete key removes selection; Ctrl+Z undo, Ctrl+Y redo; Ctrl+wheel horizontal zoom; Alt held disables snap.
- Never push unless the user asks; local commits on the feature branch.

## Review Focus

1. Clip trimmed to zero/negative length or sliced exactly at its edge → rejected (no empty clips), model unchanged.
2. Clip dragged before bar 1 or below the last lane → clamped to frame 0 / existing lanes.
3. Undo after delete/slice restores the exact clip (offset, length, gain, mute) in the engine, not just the UI.
4. Metronome on while looping → click lands on each beat including the loop wrap (no double/missing click at the boundary).
5. Master volume 0 → silence; >1 clamps to 1; NaN ignored.

---

### Task 1: Engine — metronome, master volume, clip edits

**Files:** Modify `engine/include/musian/musian_engine.h`, `engine/src/engine.{h,cpp}`, `engine/src/engine_c_api.cpp`, `engine/src/core/timeline.{h,cpp}`; create `engine/src/core/metronome.{h,cpp}`; tests `engine/tests/metronome_test.cpp`, extend `engine/tests/engine_api_test.cpp`, `timeline_test.cpp`.

**Interfaces (C API, all return 0 on success, negative on error unless noted):**
- `int musian_set_metronome(MusianEngine*, int enabled);`
- `void musian_set_master_volume(MusianEngine*, float v);` (clamped 0..1; non-finite ignored)
- `int musian_set_clip_region(MusianEngine*, int clip_id, int64_t offset_frames, int64_t length_frames);` (offset ≥ 0, length ≥ 1, offset+length ≤ buffer frames; else -1)
- `int musian_set_clip_gain(MusianEngine*, int clip_id, float gain);` (0..4)
- `int musian_set_clip_mute(MusianEngine*, int clip_id, int muted);`
- `int musian_duplicate_clip(MusianEngine*, int clip_id, int track_id, int64_t start_frame);` returns new clip id (shares the decoded buffer) or negative.
- `Clip` gains `bool mute`. `musian_set_bpm` accepts 10–522.

Metronome: click = 2 ms decaying sine burst, 1500 Hz on bar downbeat, 1000 Hz on other beats, −12 dBFS, generated into a preallocated buffer at creation; beat positions from Transport bpm at 4/4; must fire on loop wrap.

- [ ] Step 1: tests — `MetronomeClicksOnEachBeat` (render 2 s at 120 BPM offline with metronome on and empty timeline → non-zero energy starts at frames 0, 24000, 48000, 72000 ±1, silence between bursts); `MetronomeAccentsDownbeat` (beat 0 peak frequency ≈1500, beat 1 ≈1000 via zero-crossing count); `MetronomeOnLoopWrap` (loop 0..36000 frames at 120 BPM → click at frame 0 again after wrap, none at 36000-ε); `MasterVolumeScales` (0.5 halves rendered peak; 0 silences; 2 clamps to 1; NaN keeps previous); `ClipRegionRejectsInvalid` (length 0, negative offset, past end → -1); `ClipRegionPlaysSubrange`; `ClipMuteSilences`; `DuplicateSharesBuffer` (duplicate renders identical samples at the new position); `BpmRange` (9.9 and 523 rejected, 10 and 522 accepted).
- [ ] Step 2: run → FAIL. Step 3: implement. Step 4: ctest all PASS (clang + MSVC). Step 5: commit `feat(engine): metronome, master volume, clip region/gain/mute/duplicate`.

### Task 2: App — engine bindings + transport wiring

**Files:** Modify `app/lib/engine/{musian_ffi,engine_api,engine_service}.dart`, `app/test/fake_engine.dart`, `app/lib/state/project_state.dart`, `app/lib/ui/shell/toolbar.dart`, `app/lib/ui/shell/desktop_shell.dart`. Test `app/test/transport_test.dart`.

**Interfaces:** `EngineApi` adds `setMetronome(bool)`, `setMasterVolume(double)`, `bool setClipRegion(int clipId, int offset, int length)`, `bool setClipGain(int clipId, double gain)`, `bool setClipMute(int clipId, bool muted)`, `int duplicateClip(int clipId, int trackId, int startFrame)`. `ProjectModel` adds `metronome`, `masterVolume` (default 0.8), `songMode` (default false), `loop` (`({int start, int end})?`). `ProjectState` adds `toggleMetronome()`, `setMasterVolume(double)`, `toggleSongMode()`, `pause()` (stop keeping position), `stopToStart()` (stop and position 0), `setLoop(int start, int end)` / `clearLoop()`.

- [ ] Step 1: tests (FakeEngine): Metronome pill toggles engine metronome; VOL knob drag changes `masterVolume` and engine receives it; Space plays then stops and position returns to 0; Ctrl+Space pauses and keeps position; L toggles PAT/SONG pill text; BPM 9 rejected with hint, 522 accepted.
- [ ] Step 2–4: FAIL → implement → PASS (`flutter analyze` clean). Step 5: commit `feat(app): metronome, master volume, FL transport shortcuts`.

### Task 3: App — playlist model, snap, zoom, ruler, loop

**Files:** Create `app/lib/state/playlist_view.dart` (view state: tool, snap, zoom, selection), `app/lib/ui/playlist/{ruler.dart,tool_strip.dart,grid.dart}`; split existing `app/lib/ui/shell/playlist.dart` into `app/lib/ui/playlist/playlist.dart` using them. Test `app/test/playlist_view_test.dart`.

**Interfaces:** `enum PlaylistTool { draw, select, slice, delete, mute }`; `enum Snap { none, step, beat, bar }` with `int ticks` (24/96/384, none = 1); `playlistViewProvider` (`Notifier<PlaylistView>`): `tool`, `snap` (default `beat`), `pxPerBeat` (default 32, range 8–256), `selection` (`Set<int>` clip ids), methods `setTool`, `setSnap`, `zoomAt(double factor, double anchorPx)`, `select(ids, {bool add})`, `clearSelection()`. Pure helpers in `playlist_view.dart`: `int framesPerTick(double bpm, int sampleRate)`, `int snapFrame(int frame, Snap snap, double bpm, int sr)` (round to nearest), `double frameToPx(int frame, ...)`, `int pxToFrame(double px, ...)`.

UI: tool strip at the playlist's top-left (FL order: Draw, Paint-disabled, Delete, Mute, Slice, Select, Zoom-disabled), compact icon buttons, active one in `accent`; snap dropdown (FL-style desktop menu) to the right of the tools; ruler shows bars with beat ticks scaled by zoom; click on ruler sets playhead (snapped); Ctrl+drag on ruler sets loop region (drawn as accent band, engine loop set); ruler right-click clears loop. Ctrl+wheel zooms around the mouse; plain wheel scrolls vertically, Shift+wheel horizontally.

- [ ] Step 1: tests — `snapFrame` at 120 BPM/48k: beat=24000 frames, 23999→24000, 11999→0 for beat; `Snap.none` returns input; zoom clamps to 8–256 and keeps the anchor frame under the mouse; keyboard P/E/C/D/T sets tool; ruler click at bar 3 sets position to 2 bars (192000 frames at 120 BPM); Ctrl+drag bar 2→bar 4 sets loop (96000..288000) in engine.
- [ ] Step 2–4: FAIL → implement → PASS. Step 5: commit `feat(app): playlist tools, snap, zoom, ruler and loop`.

### Task 4: App — clip editing with undo/redo

**Files:** Create `app/lib/state/history.dart` (command stack), `app/lib/ui/playlist/clip_view.dart`; modify `project_state.dart`, `playlist.dart`, `desktop_shell.dart` (Ctrl+Z/Ctrl+Y/Ctrl+B/Delete). Test `app/test/clip_edit_test.dart`.

**Interfaces:** `abstract class EditCommand { void apply(ProjectState s); void revert(ProjectState s); String get label; }`; `historyProvider` with `run(EditCommand)`, `undo()`, `redo()`, `canUndo`, `canRedo` (limit 200). `ProjectState` low-level ops used by commands: `moveClip`, `trimClip(int clipId, {int? newStart, int? newOffset, int? newLength})`, `sliceClip(int clipId, int atFrame)` → returns new clip id, `deleteClip`/`restoreClip(ClipModel, int trackId)`, `setClipMute`, `duplicateClips(Set<int>, int deltaFrames)`. `ClipModel` gains `offsetFrames`, `muted`, `gain`.

Behaviour (FL §9): Draw tool — drag clip body moves (snapped, Alt = free, can change lane); drag left/right edge trims (snapped, min length 1 step); Select tool — rubber-band selection, Ctrl+click toggles; Slice tool — click splits the clip at the snapped frame; Delete tool — click deletes (right-click in any tool also deletes, like FL); Mute tool — click toggles clip mute (muted clips drawn at 40% opacity, waveform grey). Ctrl+B duplicates the selection right after its end. Waveform drawn only for the clip's [offset, offset+length) region (use `peaks` of whole buffer, cropped).

- [ ] Step 1: tests — move snapped to beat and onto another lane, engine `moveClip` called; drag before 0 clamps to 0; drag below last lane clamps; trim right edge to 1 beat updates region in engine; trim to <1 step rejected; slice at middle produces two clips whose regions sum to the original and render positions match; slice at edge rejected; delete then Ctrl+Z restores identical clip in engine (same offset/length/gain/mute); mute toggles engine mute and opacity; Ctrl+B duplicates selection after it; redo after undo reapplies.
- [ ] Step 2–4: FAIL → implement → PASS. Step 5: commit `feat(app): FL-style clip editing with undo/redo`.

### Task 5: App — track headers (rename, mute, solo, color) + README

**Files:** Create `app/lib/ui/playlist/track_header.dart`; modify `playlist.dart`, `project_state.dart`, `README.md` (desktop-only instructions, remove Android). Test `app/test/track_header_test.dart`.

Behaviour: header 120 px with color strip (palette clip colors), name (double-click → inline `EditableText`, Enter/Esc), small round mute LED (green on = audible, like FL) and solo on right-click of the LED or Ctrl+click; track mute/solo changes are undoable commands.

- [ ] Step 1: tests — rename via double-click + Enter; Esc cancels; LED click mutes (engine `setTrackMute`); Ctrl+click solos; undo restores.
- [ ] Step 2–4: FAIL → implement → PASS. Step 5: manual check `flutter build windows --debug`, run, add a WAV from the browser, move/trim/slice/mute/duplicate/undo, metronome on, loop; screenshots of both themes. Step 6: commit `feat(app): playlist track headers; README desktop-only`.
