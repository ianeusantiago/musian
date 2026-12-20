# Musian 16 — Sampler channel settings Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Channel settings window for sampler channels (§11.1–11.3, the parts that don't need envelopes): open by clicking the channel button; Sample tab (Start offset, Loop on/off with loop start/end and ping-pong, Declicking mode, Reverse), Keyboard (Root note, Fine tune, Pitch knob ±2 semitones per FL channel pitch, in cents), Misc tab (Polyphony max voices, Mono, Porta + slide time, Cut group / Cut by). Also gives the Channel Rack row its PITCH knob, so pitch automation from plan 13 becomes reachable from the UI.

**Architecture:** Engine: per-channel `SamplerParams` in the channel snapshot (immutable, published like other channel data): `startOffset 0..1`, `loopOn`, `loopStart/loopEnd 0..1`, `pingPong`, `declick` (0 none, 1 out-only 10 ms default, 2 transient 10 ms, 3 generic 20 ms, 4 smooth 100 ms, 5 crossfade 200 ms), `reverse`, `rootNote` (MIDI, default 60 = C5 in FL naming), `fineCents −100..100`, `pitchCents −200..200` (the channel PITCH knob; automation kind 2 drives this same value), `maxVoices 0 = unlimited..32`, `mono`, `porta`, `slideMs 0..2000`, `cutGroup 0..32`, `cutBy 0..32`. Sampler voices honour them per note (rate = 2^((note−root)/12 + (fine+pitch)/1200) × stretch rate); reverse reads the buffer backwards without copying; loop wraps with a 64-frame crossfade at the loop point (ping-pong reverses direction); declick applies the chosen in/out ramp; a note-on of a channel whose cutGroup = X releases (10 ms) voices of every channel with cutBy = X (and "cut itself" when cutGroup == cutBy on the same channel); maxVoices steals the oldest with a 10 ms release; mono+porta glides pitch over slideMs. App: ChannelSettingsWindow (WindowKind.channelSettings) with tabs "Sample" and "Misc" (the "INS" envelopes tab is the next plan), FL-like layout, flat purple knobs, waveform strip showing start/loop markers draggable; Channel Rack row PITCH knob (purple) next to VOL.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §11.1–11.3.

## Global Constraints

- Defaults reproduce today's sound exactly (start 0, loop off, declick out-only 10 ms, no reverse, root C5=60, fine 0, pitch 0, unlimited voices, poly, no cut groups) — existing tests must pass unchanged.
- Start offset applies to every trigger (steps and notes); loop points are clamped so loopEnd − loopStart ≥ 64 frames; the loop runs only while the note is held; steps count as notes one step long.
- Time-stretched samples (project BPM stretch): offset/loop points are in source-file positions; pitch changes apply on top of stretch.
- Cut: the cutting note-on and the cut release happen at the same sample frame.
- Every control undoable (knob drags are one undo step per gesture), saved in `.musian` channel `sampler:{…}` (optional, old files → defaults), automatable via the existing knob context menu for: pitch, start offset (new automation kind if needed — document).
- Desktop look, both themes, hints in Portuguese; no GUI automation for checks; never push unless asked.

## Review Focus

1. Loop + reverse + ping-pong combination stays inside the buffer (no OOB at edges, no clicks at turnarounds).
2. Cut group with both channels triggered in the same block at different offsets is sample-accurate.
3. maxVoices = 1 without mono: retrigger cuts the previous voice with a release, no click.
4. Pitch automation (kind 2) and the PITCH knob agree (same value, knob shows live automated value).
5. Old projects sound identical (bit-identical render of a fixture project before/after).

---

### Task 1: Engine sampler params

**Files:** modify `engine/src/core/sampler.{h,cpp}`, `engine/src/engine.{h,cpp}`, C API header + impl; tests `engine/tests/sampler_params_test.cpp` (unique temp folders per test).

**Interfaces (C API):** `int musian_channel_sampler_param(MusianEngine*, int ch, int param, float value)` with param ids 0 startOffset, 1 loopOn, 2 loopStart, 3 loopEnd, 4 pingPong, 5 declick, 6 reverse, 7 rootNote, 8 fineCents, 9 pitchCents, 10 maxVoices, 11 mono, 12 porta, 13 slideMs, 14 cutGroup, 15 cutBy → 0 / −1 bad channel / −2 bad param / −3 out of range; `float musian_channel_sampler_get(…, int ch, int param)`.

- [ ] Step 1 (RED): defaults bit-identical render vs current engine on a fixture; start offset 0.5 starts mid-file; root/fine/pitch rates exact (cents math); reverse plays backwards; loop holds while note held, wraps with 64-frame crossfade, ping-pong turns; loop+reverse+pingpong edge safety (OOB-free, no NaN); each declick mode's ramp length; cut group/cut by incl. cut itself, sample-accurate within a block; maxVoices steal with 10 ms release; mono+porta glide time; stretch + pitch combined; pitch automation kind 2 writes pitchCents (get returns it); params via C API validation.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`). Step 5: commit `feat(engine): sampler channel settings`.

### Task 2: App Channel settings window and PITCH knob

**Files:** create `app/lib/ui/channel_settings/channel_settings_window.dart` (+ sample tab, misc tab, waveform markers), `app/lib/state/sampler_settings.dart`; modify Channel Rack row (PITCH knob; clicking the channel button opens settings — keep existing behaviours), window manager (WindowKind.channelSettings), automation menu on the new knobs, engine bindings + FakeEngine, document + replay, history. Tests `app/test/channel_settings_test.dart`.

- [ ] Step 1 (RED, FakeEngine): channel button opens the window for that channel (one per channel, re-click focuses); every control sends its param and is undoable (one step per drag); waveform start/loop markers drag with clamp; declick dropdown; root note picker (C0..B8 FL naming); Misc tab polyphony/mono/porta/slide/cut group/cut by; PITCH knob on the row (purple, ±200 cents, double-click resets) and "Criar clipe de automação" on it creates kind-2 automation; knob shows live automated value; document round trip; old document → defaults; synth channels don't open this window (they open the synth window as today); channel delete closes its settings window.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): channel settings window and PITCH knob`.
