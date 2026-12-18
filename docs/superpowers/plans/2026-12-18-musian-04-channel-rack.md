# Musian 04 — Channel Rack, Sampler, PAT mode + BPM stretch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Channel Rack works (F6): sampler channels with mute/solo LED, pan and volume knobs, a 16-step sequencer per channel that plays in PAT mode in sync with the transport and global SWING; samples and audio clips stretch to the project BPM by default (setting to turn it off).

**Architecture:** The engine gets a pattern sequencer: channels (decoded sample + volume/pan/mute/solo) and a step grid published as an immutable snapshot (same SPSC/atomic-swap pattern as the timeline). In PAT mode the transport loops the current pattern (1 bar) and the audio thread triggers one-shot sampler voices sample-accurately at step boundaries (with swing). Time-stretch uses the header-only MIT library Signalsmith Stretch, run off the audio thread when the BPM, the clip, or the setting changes; the audio thread only plays the pre-rendered buffer.

**Tech Stack:** C++20 engine (googletest), Signalsmith Stretch (vendored, MIT), Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (§2 FL look, §7, §10 BPM stretch). FL reference: docs/reference/FL_Studio_2026_guia_completo.md §3.2, §7.1–7.3, §7.5, §11.1.

## Global Constraints

- Desktop look only: no Material ripples/dialogs/snackbars; FL-style compact controls; status via `hintProvider`; colors from `MusianPalette`; themes **Lab White** and **Smoke**; knobs are the existing flat `Knob` (pan and volume per channel use it at small size).
- No allocation, locks or I/O on the audio thread; at most 32 simultaneous sampler voices (oldest stolen).
- Step = 1/16 note; default 16 steps (1 bar 4/4); steps have no duration (one-shot to sample end); left click turns a step on, right click off; columns alternate shade every 4 steps (FL §7.3).
- New sampler channel volume default 0.78 (≈ −5.2 dB, FL §7.2); pan default 0.
- LED: click mute, Ctrl+click or right-click solo (same as playlist track LED).
- Swing 0–100% (SWING knob, global): delays every second 1/16 step by `swing * 0.5 * stepLength`.
- PAT mode: transport loops the current pattern length; SONG mode: timeline as before (pattern clips in the playlist are a later plan).
- Stretch on by default; Opções menu item "Ajustar samples ao BPM do projeto" (already exists in settings) turns it off; pitch preserved; original BPM read from the file name (`(\d{2,3})\s*bpm`, case-insensitive) else assumed equal to the project BPM (no stretch) — manual override per clip/channel via setOriginalBpm.
- Branding: no "Fruity", Image-Line, Xfer, Roland names.
- Never push unless the user asks.

## Review Focus

1. A step at the very end of the pattern triggered right before the loop wrap and step 1 right after → both play, none doubled or skipped.
2. Retriggering the same channel fast (all 16 hats on at 522 BPM) → no clicks beyond FL default 10 ms out-declick, voice cap respected, no allocation.
3. Deleting a channel while its voice is playing → no crash, voice stops.
4. BPM changed while stretched clips exist → re-stretch happens off the audio thread; playback keeps the old buffer until the new one is swapped in.
5. Stretch toggle off → original-tempo buffers are used immediately; toggle back on reuses cached stretched buffers when the BPM hasn't changed.

---

### Task 1: Engine — channels, step sequencer, sampler voices, PAT mode

**Files:** Create `engine/src/core/sequencer.{h,cpp}`, `engine/src/core/sampler.{h,cpp}`; modify `engine/src/engine.{h,cpp}`, `engine/src/engine_c_api.cpp`, `engine/include/musian/musian_engine.h`, `engine/src/core/transport.{h,cpp}`, `engine/CMakeLists.txt`; tests `engine/tests/sequencer_test.cpp`, `engine/tests/sampler_test.cpp`.

**Interfaces (C API; 0 ok / negative error unless noted):**
- `int musian_add_channel(MusianEngine*, const char* path);` → channel id (decodes like `musian_load_clip`) or negative.
- `int musian_remove_channel(MusianEngine*, int channel_id);`
- `int musian_set_channel_volume(MusianEngine*, int ch, float v);` (0..1.25), `..._pan(..., float p)` (−1..1), `..._mute(..., int)`, `..._solo(..., int)`.
- `int musian_set_step(MusianEngine*, int ch, int step, int on);` (0 ≤ step < pattern length).
- `int musian_set_pattern_length(MusianEngine*, int steps);` (1..512, default 16).
- `int musian_set_swing(MusianEngine*, float swing);` (0..1).
- `int musian_set_song_mode(MusianEngine*, int song);` (0 = PAT, default).
- `int musian_preview_channel(MusianEngine*, int ch);` (one-shot now, used by Ctrl+click on the channel button).

- [ ] Step 1: tests — `StepTriggersAtSixteenth` (120 BPM, 48 kHz, step 0 and 4 on → onsets at frames 0 and 24000 ±1); `PatternLoopsAndWrapsCleanly` (step 15 and step 0 on, render 2 bars → onsets at 0, 22500, 48000, 70500, 96000 each once); `SwingDelaysEvenSteps` (swing 1.0, step 1 on → onset at 3000 + 1500 = 4500); `MuteAndSoloSilence`; `PanAndVolumeApplied` (pan −1 → right channel silent); `VoiceCapIsThirtyTwo` (33 simultaneous triggers → 32 voices, oldest stolen with ≤10 ms fade); `RemoveChannelWhilePlaying` (no crash, silence after); `SongModeIgnoresPattern`; `PreviewPlaysImmediately`; parameter range rejections.
- [ ] Step 2: run → FAIL. Step 3: implement (voices preallocated; channel snapshot swap like timeline). Step 4: ctest all PASS. Step 5: commit `feat(engine): channel rack sequencer, sampler voices, PAT mode`.

### Task 2: App — Channel Rack window

**Files:** Create `app/lib/state/channel_rack.dart`, `app/lib/ui/channel_rack/{channel_rack.dart,channel_row.dart,step_button.dart}`; modify `app/lib/engine/{musian_ffi,engine_api,engine_service}.dart`, `app/test/fake_engine.dart`, `app/lib/ui/shell/desktop_shell.dart` (replace the `_Soon()` placeholder for `WindowKind.channelRack`), `app/lib/ui/shell/toolbar.dart` (SWING knob → engine swing; PAT/SONG pill → engine song mode), `app/lib/ui/shell/browser_panel.dart` (dragging/double-clicking an audio file onto the rack adds a channel). Test `app/test/channel_rack_test.dart`.

**Interfaces:** `EngineApi` mirrors Task 1 (`int addChannel(String path)` async like loadClip, `removeChannel`, `setChannelVolume/Pan/Mute/Solo`, `setStep(int ch, int step, bool on)`, `setPatternLength`, `setSwing(double)`, `setSongMode(bool)`, `previewChannel`). `ChannelModel {id, name, path, volume, pan, mute, solo, steps (List<bool>)}`; `channelRackProvider` (`Notifier<List<ChannelModel>>`) with `add(path)`, `remove(id)`, `toggleStep(id, i)`, `setStep(id, i, on)`, `setVolume/Pan`, `toggleMute/Solo`; step/mute/solo/volume/pan edits are undoable `EditCommand`s via `historyProvider`. A new project starts with an empty rack, which shows FL-like "+" row ("Adicionar canal…" opens the audio picker).

UI (FL §3.2 row order, left→right): LED, pan knob, volume knob, mixer slot text `---`, channel button (name; click = select, Ctrl+click = preview, right-click = desktop menu with "Renomear", "Apagar canal", "Preencher a cada 2/4/8 passos"), 16 step buttons (4-step groups alternate shade, on = accent), selection light. Paint-drag across steps turns them on (left) / off (right) like FL.

- [ ] Step 1: tests — F6 opens the rack; adding a file creates a row named after the file and calls engine addChannel; clicking step 5 calls setStep(ch,4,true); right-click turns off; drag across 4 steps turns all on; LED click mutes, Ctrl+click solos; "Preencher a cada 4 passos" sets steps 0,4,8,12; SWING knob drag calls setSwing; PAT/SONG pill calls setSongMode; Ctrl+Z restores a toggled step in the engine; removing a channel calls removeChannel.
- [ ] Step 2–4: FAIL → implement → PASS (analyze clean). Step 5: commit `feat(app): FL-style channel rack with step sequencer`.

### Task 3: Engine + app — time-stretch to project BPM

**Files:** Vendor `engine/third_party/signalsmith-stretch/` (pinned release, MIT license file kept) and its dependency `signalsmith-linear` if required; create `engine/src/core/stretcher.{h,cpp}` (offline stretch of an AudioBuffer by ratio, pitch preserved), `engine/src/core/stretch_cache.{h,cpp}` (keyed by source id + ratio; worker thread; atomic swap of the playable buffer); modify engine clip/channel playback to use the current playable buffer; C API `int musian_set_stretch_enabled(MusianEngine*, int on)` (default 1), `int musian_set_original_bpm(MusianEngine*, int clip_or_channel_id, int is_channel, double bpm)` (0 = unknown → no stretch). App: `EngineApi.setStretchEnabled`, `setOriginalBpm`; on import/add parse BPM from file name (`(\d{2,3})\s*bpm`, case-insensitive, 20–999) and call setOriginalBpm; settings toggle "Ajustar samples ao BPM do projeto" calls setStretchEnabled. Clip widths in the playlist follow the stretched length (engine reports via `musian_clip_length`).

- [ ] Step 1: tests (engine) — `StretchKeepsPitch` (1 kHz sine at original 100 BPM, project 120 → length × 100/120 ±1%, dominant frequency 1 kHz ±2%); `StretchOffPlaysOriginal`; `BpmChangeSwapsAfterWorker` (old buffer until ready, then new; no audio-thread allocation — verify by instrumented allocator hook used in existing tests if any, else by design review); `CacheReusedWhenToggledBack`. (app) — file "loop 90bpm.wav" sets original 90; "kick.wav" sets none; settings toggle calls setStretchEnabled(false); clip width shrinks when BPM rises.
- [ ] Step 2–4: FAIL → implement → PASS (ctest + flutter test; MSVC build via `flutter build windows --debug`). Step 5: commit `feat: stretch samples to project BPM (on by default)`.

### Task 4: Polish + manual check

- [ ] Run the app, build a 4-channel beat (kick/snare/hat/808 from any local WAVs or generated test tones written to the scratchpad), toggle swing, PAT/SONG, metronome, stretch on/off; screenshots in Lab White and Smoke; fix visual mismatches (alignment of rows, knob sizes, step shading). Commit `fix(app): channel rack polish` if anything changed.
