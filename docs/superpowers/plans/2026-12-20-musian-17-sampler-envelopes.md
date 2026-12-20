# Musian 17 — Sampler envelopes, LFOs and filter (INS tab) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's sampler "INS" tab (guide §12): targets Panning, Volume, Mod X, Mod Y, Pitch; four envelopes (Volume, Mod X, Mod Y, Pitch — Pan has none) and five LFOs (one per target), plus the channel filter where Mod X = cutoff and Mod Y = resonance. Each envelope is off until its orange LED is enabled.

**Architecture:** Engine: extend plan 16's per-channel `SamplerParams` snapshot with `InsParams`: for each target t in {0 pan, 1 vol, 2 modX, 3 modY, 4 pitch}: envelope (t≠pan) `on, delay, attack, hold, decay, sustain, release` (times 0..1 normalised → seconds with the synth's curves; sustain level 0..1), `tension attack/decay/release −1..1`, `amount −1..1` (amount ignored for volume; for pitch ±1 = ±12 semitones), `tempoSync` (times in beats); LFO `amount −1..1` (negative inverts phase), `speed` (0..1 → 0.05–20 Hz free, or 1/16..8 bars synced), `shape` (sine, triangle, square), `delay`, `attack`, `tempo` sync flag, `global` flag (free-running channel phase vs reset per note). Channel-level `modX 0..1` (default 1 = cutoff 100%), `modY 0..1` (default 0), filter type (0 Fast LP default, 1 LP, 2 BP, 3 HP, 4 Notch, 5 LP x2, 6 SVF LP, 7 SVF LP x2). Per voice: modX/modY = base + env×amount + LFO; filter bypassed exactly when type = Fast LP, cutoff 100%, res 0% and no modulation targets them (default → bit-identical). Volume envelope on: note-off enters release (and the voice ends at release end, so sustained samples stop like FL); volume env off: today's behaviour (sample plays to its end / declick). Reuse engine/src/synth envelope.h (DAHDSR + tension if available; add tension if not), lfo.h, svf.h/biquad.h. All per-voice state preallocated; no audio-thread allocation. Mod X / Mod Y also become automation targets (new automation kinds, document ids). App: "INS" tab in ChannelSettingsWindow between Sample and Misc: target selector (PAN VOL MOD X MOD Y PITCH buttons, FL order), envelope panel with orange LED, 7 knobs + 3 tension knobs + amount + tempo toggle, an envelope graph that draws the DAHDSR shape live (draggable points optional — not required), LFO panel (amount, speed, delay, attack, shape buttons, tempo, global), filter panel (Mod X/Mod Y knobs + type dropdown, desktop-style menu). Knob style: flat purple; LED orange.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §12.

## Global Constraints

- Defaults reproduce today's output bit-identically (all envelopes off, LFO amounts 0, Fast LP at 100%/0%) — golden render test.
- Pitch modulation stacks on root/fine/PITCH knob/automation from plan 16 and on BPM stretch; volume env multiplies after declick; pan mod is added to channel pan and clamped.
- Times: delay/hold/attack/decay/release ranges match the Musian Synth (plan 10) mapping; tempo-synced times in beats from project BPM.
- LFO global = one phase per channel (advances while transport runs), non-global = phase 0 at each note-on; LFO delay/attack ramp the depth per note.
- Filter coefficient changes smoothed (no zipper), stable at resonance 100% (no NaN/blow-up), cutoff clamped below Nyquist.
- Everything saved in `.musian` under the channel's `sampler:{ins:{…}}` (optional; old files → defaults), undoable one step per gesture, Mod X/Mod Y automatable via the knob menu.
- No allocation/locks/I/O on the audio thread; MSVC /WX clean; desktop look only (no Material dialogs/menus), both themes, Portuguese hints; no GUI automation; never push unless asked.

## Review Focus

1. Volume envelope on + steps (one-step notes) + cut groups: the release and the cut fade don't double-attenuate or click.
2. Resonance 100% with fast cutoff modulation (env amount ±1, LFO 20 Hz) stays finite and bounded.
3. Tempo change mid-note with tempo-synced envelope/LFO: no jump larger than one smoothing step.
4. Mono/porta voices (plan 16) keep envelope state on glide (no retrigger) only if FL does — rule: retrigger envelopes on each note (FL default), document it.
5. Export render equals realtime render for a project using all INS features (block-size independence).

---

### Task 1: Engine INS params, per-voice modulation and filter

**Files:** modify `engine/src/core/sampler.{h,cpp}`, `engine/src/engine.{h,cpp}`, synth envelope/lfo helpers if shared, C API header + impl, automation kinds; tests `engine/tests/sampler_ins_test.cpp` (unique temp folders per test).

**Interfaces (C API):** `int musian_channel_ins_param(MusianEngine*, int ch, int target, int param, float value)` / `float musian_channel_ins_get(…, int ch, int target, int param)`: target 0..4 (pan, vol, modX, modY, pitch), target 5 = filter/channel (param 0 modX base, 1 modY base, 2 filter type). Envelope params 0 on, 1 delay, 2 attack, 3 hold, 4 decay, 5 sustain, 6 release, 7 attackTension, 8 decayTension, 9 releaseTension, 10 amount, 11 envTempo; LFO params 20 amount, 21 speed, 22 delay, 23 attack, 24 shape, 25 tempo, 26 global. Returns 0 / −1 bad channel / −2 bad target or param (incl. envelope on pan) / −3 out of range. Automation: new kinds for Mod X and Mod Y (ids documented in the report).

- [ ] Step 1 (RED): defaults bit-identical golden; volume env shapes (each stage length, sustain level, release on note-off ends the voice, tension curvature monotonic); env off keeps old behaviour; pitch env amount ±1 = ±12 semitones exact at sustain; modX env drives cutoff (spectral energy drops); LFO shapes/speed/phase invert/delay/attack/global vs per-note phase/tempo sync; pan LFO = autopan bounded; filter types each attenuate the expected band; resonance 100% + fast modulation finite; tempo change mid-note smooth; export vs realtime equality with odd block sizes; mono/porta retriggers envelopes; C API validation; automation kinds Mod X/Mod Y.
- [ ] Steps 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`). Step 5: commit `feat(engine): sampler envelopes, LFOs and filter`.

### Task 2: App INS tab

**Files:** create `app/lib/ui/channel_settings/ins_tab.dart` (+ `envelope_graph.dart`), extend `app/lib/state/sampler_settings.dart`; modify ChannelSettingsWindow (tab order Sample, INS, Misc), channel_rack state (apply/set + undo), engine bindings + FakeEngine, document + replay, automation menu (Mod X/Mod Y). Tests `app/test/ins_tab_test.dart`.

- [ ] Step 1 (RED, FakeEngine): INS tab shows 5 target buttons; Pan shows LFO only (no envelope panel); envelope LED toggles `on`; each knob sends its param and is one undo step per drag; graph repaints on knob change (golden or painter-state test); LFO shape buttons and tempo/global toggles; filter Mod X/Mod Y knobs + type menu (desktop style, not Material); "Criar clipe de automação" on Mod X/Mod Y creates the new kinds; document round trip; old document → defaults; replay sends only non-default params; synth channels unaffected.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): sampler INS tab`.
