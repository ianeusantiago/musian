# Musian 10 — Musian Synth (built-in instrument) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A built-in subtractive synthesizer, "Musian Synth", that can be added as a Channel Rack channel (FL: Add → instrument) and played by the step sequencer, the Piano Roll and the preview keyboard, with its own plugin window, presets and `.musian` saving.

**Architecture:** Engine: a channel gets a `kind` (sampler | synth). A synth channel owns a preallocated `SynthEngine` (16 voices, oldest-voice stealing with a 10 ms fade) fed by the same note events the sampler gets (steps = note C5/MIDI 72, Piano Roll notes, preview). Per voice: 3 oscillators (PolyBLEP sine/triangle/square/saw + noise, per-osc level, coarse, fine, stereo detune) → state-variable filter (LP/HP/BP, cutoff, resonance, key tracking, its own ADSR with amount) → amp DAHDSR → pan; one LFO per channel (sine/triangle/square, rate free or tempo-synced, target volume/pitch/cutoff/pan, amount, delay). Mono mode with glide. Parameters are normalised 0..1 through a lock-free queue and smoothed; voices never allocate. Output goes to the channel's mixer insert like sampler channels. App: "Musian Synth" in Adicionar menu and in the Channel Rack add menu; the channel shows a synth icon; double-click opens its window (FL 3x Osc + channel envelope tab feel, flat knobs); factory presets.

**Tech Stack:** C++20 engine (own DSP), dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §12 (envelope, LFO, filter), §16 (synthesis), §17.2 (3x Osc).

## Global Constraints

- Name "Musian Synth" (no "3x Osc", "Fruity" or other brand names). Window title "Musian Synth — <channel name>".
- Oscillators: 3; wave {Seno, Triângulo, Quadrada, Serra, Ruído} (defaults: osc1 Serra level 100 %, osc2 Serra level 0 %, osc3 Quadrada level 0 %); level 0–100 %; coarse −24..+24 semitones; fine −100..+100 cents; stereo detune 0–50 cents; pan −100..+100. PolyBLEP band-limited (no audible aliasing at C8).
- Filter: type LP/HP/BP (default LP), cutoff 20 Hz–20 kHz log (default 20 kHz = transparent), resonance 0–100 % (Q 0.5..12), key tracking 0–100 % (default 0), envelope amount −100..+100 % (±6 octaves, default 0) with filter ADSR (A 0–10 s, D 0–10 s, S 0–100 %, R 0–10 s; defaults 0/300 ms/0/300 ms).
- Amp envelope DAHDSR: delay 0–2 s, attack 0–10 s, hold 0–2 s, decay 0–10 s, sustain 0–100 %, release 0–10 s (defaults 0/2 ms/0/300 ms/80 %/200 ms); exponential-ish curves; no clicks at attack 0 (minimum 1 ms ramp).
- LFO: shape sine/triangle/square, rate 0.05–30 Hz or tempo-synced {1/16,1/8,1/4,1/2,1 bar,2 bars} with a "Tempo" toggle, amount 0–100 %, target {Volume, Pitch (±2 semitones at 100 %), Cutoff (±4 octaves), Pan}, delay 0–2 s.
- Voices: polyphony 16 per channel; "Mono" toggle with glide 0–1 s (legato glides, retrigger off when legato).
- Master section: volume (channel volume already exists), velocity sensitivity 0–100 % (default 70 %).
- Factory presets (app-side param sets): "Init", "808", "Sub Bass", "Pluck", "Pad", "Lead", "Bell" (808 = osc1 Seno, amp A 0 D 1.2 s S 0 R 200 ms, slight Pitch envelope via LFO not needed — use coarse 0; Pluck = Serra + LP with env amount +60 % short decay; others reasonable). Presets menu in the window header; user can't save presets yet.
- No allocation, locks or I/O on the audio thread; denormals flushed; CPU: 16 voices × 3 osc at 48 kHz must render a 512-frame block in < 1 ms on the dev machine (bench test, Release-free measure acceptable in Debug with a looser bound noted).
- Step sequencer triggers C5 (MIDI 72) as for samplers; Piano Roll notes and the preview keyboard work unchanged; swing applies to steps only.
- Every synth edit (param change on mouse-up, preset load, mono toggle) is undoable; saved in `.musian` as ChannelDoc `kind: "synth"`, `synth: {params:[...]}` (no sample); version stays 1; old files default to sampler.
- Desktop look only; flat knobs (purple for synth params); both themes Lab White and Smoke; hints in Portuguese.
- No GUI automation for checks (memory); the controller asks the user to look.
- Never push unless the user asks.

## Review Focus

1. Note-off while in attack/decay releases from the current level (no jump); voice steal fades in 10 ms.
2. Extreme params (resonance 100 % + cutoff sweep, coarse +24 at C8, detune max) stay finite, no NaN, no blow-up.
3. Mono + glide with overlapping Piano Roll notes glides and returns correctly when the newer note ends.
4. Tempo-synced LFO follows BPM changes.
5. Save → open restores every synth param and channel kind; old `.musian` files still open.

---

### Task 1: Engine synth voices and channel kind

**Files:** Create `engine/src/synth/{synth_params.h,oscillator.h,envelope.h,svf.h,lfo.h,synth_engine.{h,cpp}}`; modify `engine/src/core/sequencer.{h,cpp}` / channel code to route notes to a synth or sampler by kind, `engine/src/engine.{h,cpp}`, C API header + implementation, CMakeLists. Tests `engine/tests/synth_test.cpp`, extend `engine_api_test.cpp`, `notes_test.cpp`.

**Interfaces (C API):** `int musian_add_synth_channel(musian_engine*)` → channel id (≥0) or −1 (mirrors the sampler add-channel call; routing/volume/pan/mute/solo/steps/notes/preview calls work on it unchanged); `int musian_synth_param(musian_engine*, int channel, int param, float value01)` (−1 on bad args or non-synth channel); `int musian_synth_param_count(void)`. Document param index order and every mapping in the report.

- [ ] Step 1 (RED): oscillator pitch accuracy (A4 sine → 440 Hz ±0.5 Hz via zero-crossings), PolyBLEP saw alias energy above Nyquist-fold bound at C8; envelope stages timing ±1 ms and note-off from attack mid-ramp continues from current level; filter LP at cutoff 1 kHz attenuates 8 kHz by ≥ 18 dB; res 100 % sweep finite; LFO pitch modulation depth; tempo-synced LFO period at 120 vs 140 BPM; 17th note steals oldest with fade (no step > bound); mono glide reaches target in glide time; step on a synth channel produces sound at MIDI 72 pitch; Piano Roll notes on a synth channel; preview note; param smoothing bound; bad args; perf bench (log time, assert a loose bound in Debug).
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): Musian Synth instrument channels`.

### Task 2: App synth channel, window, presets, save/undo

**Files:** Create `app/lib/state/synth.dart` (param catalog mirroring the engine mappings: name, unit, range, default, curve, format; presets), `app/lib/ui/synth/synth_window.dart`; modify `app/lib/state/channel_rack.dart` (ChannelModel `kind`, synth params, add synth channel), Channel Rack UI (add menu entry "Musian Synth", synth icon, double-click opens window instead of the sampler view), `app/lib/ui/shell/menu_bar.dart` (Adicionar → "Musian Synth"), window manager (WindowKind.synth per channel), `app/lib/engine/*` (FFI, EngineApi, FakeEngine), `app/lib/project/document.dart` (+ replay), history commands. Tests `app/test/synth_test.dart`, extend `project_document_test.dart`.

- [ ] Step 1 (RED, FakeEngine): Adicionar → Musian Synth adds a channel named "Musian Synth" with kind synth and the engine add-synth call + default params; double-click opens "Musian Synth — Musian Synth" window with sections Osc 1–3, Filtro, Envelope, LFO, Voz; knob drag on mouse-up = one undo step, engine gets the normalised value; wave selectors; Mono toggle; preset "808" sets all params (one undo step); value formats (Hz/kHz, ms/s, %, st, ct); Piano Roll opens for a synth channel; document round trip with synth params; old documents without `kind` load as sampler; delete/restore channel keeps synth params.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): Musian Synth channel, window and presets`.
