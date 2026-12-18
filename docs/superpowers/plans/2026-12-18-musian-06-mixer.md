# Musian 06 — Mixer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Mixer (F9): Master + 32 insert tracks with peak meters, pan, volume fader (post-EQ), mute/solo LED, stereo separation, phase invert, L/R swap and a 3-band EQ per track; Channel Rack channels and Playlist tracks route to an insert (default Master), via the `---` slot in the channel row or Ctrl+L.

**Architecture:** Engine renders every source (sampler channels, timeline tracks) into its target insert bus (preallocated stereo buffers), processes each insert (EQ → stereo sep/phase/swap → pan → fader → mute/solo), sums into Master, applies the Master chain and master volume, then metronome. Mixer state is an immutable snapshot like the pattern/timeline; per-track peak meters are atomics read by the app at ~30 Hz. Dart owns `mixerProvider` with undoable commands; the window is FL's strip layout.

**Tech Stack:** C++20 engine (googletest), Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (§2, §7). FL reference: docs/reference/FL_Studio_2026_guia_completo.md §3.1, §10.1–10.2, §10.4 (channel→insert only), §10.5 (rename/color).

## Global Constraints

- Desktop look only (no Material ripples/dialogs/snackbars/dropdowns; desktop menus; hints in Portuguese via `hintProvider`); colors from `MusianPalette`; themes **Lab White** and **Smoke**; knobs = existing flat `Knob`; meters green→yellow→red like FL (add palette fields).
- Inserts: index 0 = Master, 1..32 = Insert 1..32. New channels and tracks route to Master (`---` in the channel row shows the insert number otherwise).
- Fader 0..1.25 linear gain (default 0.8; FL ≈ −1.9 dB look); pan −1..1; stereo separation −1 (mono) .. 0 .. +1 (wider), mid/side; phase invert and swap are booleans; mute/solo: click mute, right-click or Ctrl+click solo (solo keeps Master audible and the routed track).
- EQ per insert: low shelf 100 Hz, peak 1 kHz (Q 0.7), high shelf 8 kHz, each ±18 dB gain, frequency draggable (20 Hz–20 kHz); RBJ biquads, coefficients computed on the control thread and published; flat by default (bypassed when all gains are 0).
- Smoothing: fader, pan and mute/solo ramp over 10 ms (no zipper/click). No allocation/locks/I/O on the audio thread.
- Meters: per insert, peak L/R with 300 ms fall-off in the app; read via one C call returning all 33×2 values.
- Shortcuts: F9 toggles the Mixer; in the Mixer, Ctrl+L routes the selected Channel Rack channel to the selected insert; F2 renames the selected insert (inline EditableText); undo/redo via the existing history for every mixer edit.
- Never push unless the user asks.

## Review Focus

1. Solo on an insert that feeds Master → only that insert (and Master) audible; un-solo restores all, with 10 ms ramps.
2. EQ at extreme settings (+18 dB at 20 Hz, 20 kHz near Nyquist at 44.1/48 kHz) → stable, no NaN/denormal blow-up (flush denormals).
3. Routing a channel to an insert while its voice plays → no click beyond the 10 ms ramp, no double-processing.
4. Deleting/restoring a channel keeps its insert routing (undo restore).
5. Meters at silence decay to zero, never NaN; app shows −∞ as empty.

---

### Task 1: Engine — mixer buses, EQ, meters, routing

**Files:** Create `engine/src/core/mixer.{h,cpp}`, `engine/src/core/biquad.h`; modify `engine/src/engine.{h,cpp}`, `engine/src/core/{sampler,timeline}.{h,cpp}` (render into a target bus), `engine/src/engine_c_api.cpp`, `engine/include/musian/musian_engine.h`, CMake; tests `engine/tests/mixer_test.cpp`.

**Interfaces (C API; 0 ok / negative error):**
- `int musian_set_insert_volume(MusianEngine*, int insert, float v);` `..._pan(..., float)`, `..._mute(..., int)`, `..._solo(..., int)`, `..._stereo_sep(..., float)`, `..._phase_invert(..., int)`, `..._swap(..., int)` (insert 0..32).
- `int musian_set_insert_eq(MusianEngine*, int insert, int band /*0 low,1 mid,2 high*/, float freq_hz, float gain_db);`
- `int musian_route_channel(MusianEngine*, int ch, int insert);` `int musian_route_track(MusianEngine*, int track, int insert);`
- `int musian_mixer_peaks(MusianEngine*, float* out /*33*2 floats L,R*/);`
- `musian_master_peak` keeps working (= insert 0 after master volume).

- [ ] Step 1: tests — `ChannelRoutesToInsert` (route ch→3, insert 3 volume 0 → silence; master volume unaffected for other channels); `FaderAndPanApplied`; `MuteRampsTenMs`; `SoloIsolatesInsert` (solo 3: sources on Master directly and on insert 4 silent, 3 audible); `StereoSepMonoAndWide` (−1 → L==R); `PhaseAndSwap`; `EqLowShelfBoostsBass` (+12 dB at 100 Hz → 100 Hz sine gain ≈ ×3.98 ±10%, 5 kHz ≈ ×1 ±5%); `EqExtremeStable` (+18 dB at 20 Hz and 20 kHz, 10 s of noise → finite, bounded); `EqFlatIsBypassed` (bit-identical output); `PeaksReported` (sine 0.5 on insert 2 → peak ≈0.5×gain; silence → decays to 0 within 1 s and never NaN); `RouteWhilePlayingNoDoubleProcessing`; `TrackRoutesToInsert`; invalid insert index → −1.
- [ ] Step 2: run → FAIL. Step 3: implement (denormal flush on the audio thread, e.g. FTZ/DAZ via `_mm_setcsr` per render call). Step 4: ctest all PASS; `flutter build windows --debug` builds. Step 5: commit `feat(engine): mixer inserts, 3-band EQ, routing and meters`.

### Task 2: App — Mixer window + routing UI

**Files:** Create `app/lib/state/mixer.dart` (InsertModel {index, name, color, volume, pan, mute, solo, stereoSep, phase, swap, eq bands}; `mixerProvider`; undoable commands; `selectedInsertProvider`), `app/lib/ui/mixer/{mixer.dart,insert_strip.dart,meter.dart,eq_panel.dart}`; modify `app/lib/engine/*` + `app/test/fake_engine.dart`, `app/lib/state/channel_rack.dart` (ChannelModel.insert; restore keeps routing), `app/lib/state/project_state.dart` (TrackModel.insert), `app/lib/ui/channel_rack/channel_row.dart` (`---`/number slot: drag up/down changes insert like FL, hint "Arraste para escolher a faixa do Mixer"), `app/lib/ui/shell/desktop_shell.dart` (F9 window replaces placeholder). Test `app/test/mixer_test.dart`.

UI (FL §3.1, "Wide" layout): strips left→right Master, then Insert 1..32 in a horizontal scroll; each strip: name (double-click or F2 renames), meter (L/R bars), mute LED, pan knob, stereo sep knob (small), phase/swap toggles (tiny icon buttons), fader (vertical, desktop-style thin track + flat cap), selection outline in accent; right dock: EQ graph of the selected insert (curve drawn from the three bands; drag a band handle = freq (x) + gain (y)), three gain sliders beside it. Meters polled at 30 Hz from the existing tick.

- [ ] Step 1: tests — F9 opens the Mixer with Master + 32 strips; fader drag calls setInsertVolume and undo restores it in the engine; LED click mutes, right-click solos; pan knob; phase/swap toggles; EQ handle drag calls setInsertEq(band, freq, gain) with values in range; rename via double-click + Enter; channel row slot drag up by 3 notches routes the channel to insert 3 (routeChannel) and shows "3"; Ctrl+L in the Mixer routes the selected channel to the selected insert; deleting and undoing a channel keeps its insert; meter widget shows empty at peak 0 and full at 1.0; meters decay over 300 ms.
- [ ] Step 2–4: FAIL → implement → PASS (analyze clean). Step 5: commit `feat(app): FL-style mixer with routing and EQ`.

### Task 3: Manual check + polish

- [ ] Build, run, route a tone channel to Insert 1, play in PAT mode: meters move, EQ curve responds, mute/solo audible behaviour sane; screenshots in Lab White and Smoke; fix visual mismatches. Commit `fix(app): mixer polish` if anything changed.
