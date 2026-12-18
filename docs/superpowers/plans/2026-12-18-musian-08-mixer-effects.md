# Musian 08 — Mixer effect slots Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL-style effect slots on every Mixer insert (Master included) with a first set of built-in effects — Filter, Delay, Reverb, Compressor, Limiter and Distortion — each opening its own plugin window with flat knobs, saved in `.musian` and undoable.

**Architecture:** Engine: each insert gets `kSlots` preallocated slots processed top to bottom after the insert EQ and before the fader (FL order: slots → fader). A slot holds an `Effect` (abstract `prepare(sampleRate)`, `process(L,R,n)`, `setParam(i,v)`, `reset()`), a mix (dry/wet, 0..1) and an enabled flag. Effects are created on the control thread, handed to the audio thread through the existing SPSC queue and retired on the control thread (no alloc/free on the audio thread). Parameters are normalised 0..1 floats sent through the queue and smoothed (10 ms) inside the effect. App: slot list in the Mixer's right panel (under the EQ), plugin picker menu, per-effect window built from a parameter table (name, unit, range, default, curve), document field `fx` per insert.

**Tech Stack:** C++20 engine (own DSP, no new third-party code), dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; master feature list docs/reference/FL_Studio_2026_guia_completo.md §10.3 (slots) and §19 (effects).

## Global Constraints

- 10 slots per insert (as in the user's reference screenshots; constant `kSlots = 10` in engine and app so it can grow to 25 later). Signal flows top → bottom; order matters.
- Effects and their parameters (normalised 0..1 in the API; units shown in the UI):
  - **Filter**: type (LP/HP/BP, 3 steps), cutoff 20 Hz–20 kHz log (default 20 kHz for LP), resonance 0.5–10 Q (default 0.707). State-variable (TPT/SVF) filter.
  - **Delay**: time 1/32–1 bar tempo-synced steps {1/32,1/16,1/16 dotted,1/8,1/8 dotted,1/4,1/4 dotted,1/2,1} (default 1/8 dotted), feedback 0–95 % (default 40 %), ping-pong on/off (default on), high-cut 1–20 kHz (default 8 kHz). Max buffer 4 s preallocated in `prepare`.
  - **Reverb**: size 0–1 (default 0.6), decay/damping 0–1 (default 0.5), pre-delay 0–200 ms (default 10 ms), width 0–1 (default 1). Freeverb-style (8 comb + 4 allpass per channel, own implementation).
  - **Compressor**: threshold −60–0 dB (default −18), ratio 1–20 (default 4), attack 0.1–100 ms (default 10), release 10–1000 ms (default 120), makeup 0–24 dB (default 0); stereo-linked peak detector.
  - **Limiter**: ceiling −12–0 dB (default −0.3), release 1–500 ms (default 50); 1 ms lookahead, never exceeds the ceiling (sample peak).
  - **Distortion**: drive 0–36 dB (default 12), tone 1–20 kHz (default 12 kHz), output −24–0 dB (default −6); tanh soft clip.
- Display names are Musian's own ("Filter", "Delay", "Reverb", "Compressor", "Limiter", "Distortion"); never "Fruity" or other brand names.
- Slot: mix knob 0–100 % (default 100 %), green LED on/off; insert-wide "slots on/off" switch. Disabled slot or switch off = bit-exact bypass. Mix/enable changes ramp 10 ms (no clicks).
- No allocation, locks or I/O on the audio thread; effect swap is lock-free; old effect retired on the control thread. Denormals stay flushed (existing FTZ/DAZ).
- Slot interactions (FL): click the slot's arrow/empty slot → picker menu (effects list + "Nenhum"); right-click slot → menu: Substituir, Apagar, Renomear, Mover para cima/baixo; drag or Shift+wheel reorders; double-click a loaded slot opens its window. Plugin windows are Musian windows (window manager) with flat knobs (same knob widget as VOL/PITCH, purple), title "<Efeito> — <Insert>".
- Every slot edit (add, remove, replace, reorder, rename, mix, enable, parameter change on mouse-up) is undoable.
- `.musian`: each mixer insert gains optional `"fx":[{"slot","type","name","enabled","mix","params":[...]}]`; still version 1 (missing field = empty slots); unknown effect type → slot left empty with a hint.
- Never push unless the user asks.

## Review Focus

1. Swapping/removing an effect while playing: no clicks, no crash, no allocation on the audio thread, old effect freed later.
2. Delay/Reverb tails: bypassing then re-enabling must not replay stale buffer content (reset on enable).
3. BPM change while Delay is loaded re-syncs the delay time without zipper noise.
4. Limiter on Master: output never exceeds the ceiling for a full-scale square wave + random spikes.
5. Save → open restores slot order, types, names, enable, mix and every parameter exactly.

---

### Task 1: Engine slots and effects

**Files:** Create `engine/src/fx/{effect.h,filter.cpp/.h,delay.cpp/.h,reverb.cpp/.h,compressor.cpp/.h,limiter.cpp/.h,distortion.cpp/.h,fx_factory.cpp/.h}`; modify `engine/src/core/mixer.{h,cpp}`, `engine/src/engine.{h,cpp}`, `engine/include/musian/musian_engine.h`, `engine/src/musian_engine.cpp` (C API), `engine/CMakeLists.txt`. Tests `engine/tests/fx_test.cpp`, extend `mixer_test.cpp`, `engine_api_test.cpp`.

**Interfaces (C API):** `int musian_fx_set(musian_engine*, int insert, int slot, int type /*0 none,1 filter,2 delay,3 reverb,4 compressor,5 limiter,6 distortion*/)`, `int musian_fx_param(…, int insert, int slot, int param, float value01)`, `int musian_fx_mix(…, int insert, int slot, float mix)`, `int musian_fx_enable(…, int insert, int slot, int on)`, `int musian_fx_slots_enable(…, int insert, int on)`, `int musian_fx_move(…, int insert, int from, int to)`, `int musian_fx_param_count(int type)`; all return 0 ok / −1 bad args. Effects see the engine BPM (delay sync) via `setTempo(bpm)` called by the mixer on change.

- [ ] Step 1: tests (RED) — per effect: impulse/sine responses (filter LP at 1 kHz attenuates 10 kHz by ≥ 20 dB, HP the opposite; delay impulse reappears at the synced time ±1 sample at 120 BPM and feedback decays; reverb tail energy > 0 after 0.5 s and finite/no NaN after 10 s of noise; compressor at ratio 4 threshold −18 reduces a −6 dB sine to ≈ −15 dB ±1 dB after attack; limiter never exceeds ceiling on square+spikes; distortion output bounded and odd-harmonic content rises with drive); slot chain order (filter→distortion ≠ distortion→filter); disabled slot is bit-exact bypass; mix 0 = dry; set/replace/remove while processing blocks in a loop with no NaN and no allocation (use an allocation-counting hook if the tests already have one, else assert via a custom operator new counter in the test binary scope during `process`); param smoothing: step change produces no sample delta above a bound; C API bad args return −1.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`, all pass). Step 5: commit `feat(engine): mixer effect slots with filter, delay, reverb, compressor, limiter, distortion`.

### Task 2: App slots, picker, plugin windows, save/undo

**Files:** Create `app/lib/state/effects.dart` (effect catalog: type, display name, params with unit/range/default/curve/format; slot model; `effectsProvider` or extend `mixerProvider` InsertModel with `slots`), `app/lib/ui/mixer/fx_slots.dart`, `app/lib/ui/fx/effect_window.dart`; modify `app/lib/engine/*` (FFI bindings + EngineApi + FakeEngine), `app/lib/ui/mixer/mixer_window.dart`, `app/lib/ui/shell/window_manager.dart` (new WindowKind.effect with insert/slot), `app/lib/project/document.dart` (InsertDoc.fx), project replay in `app/lib/state/project_file.dart`/mixer loadFrom, history commands. Tests `app/test/fx_test.dart`, extend `project_document_test.dart`.

- [ ] Step 1: tests (RED, FakeEngine) — picker adds Reverb to Insert 2 slot 1 → engine receives fx_set(2,0,3) and default params; knob drag on mouse-up is one undo step and engine gets the normalised value; LED toggles enable; mix knob; right-click menu Apagar/Substituir/Renomear/Mover; Shift+wheel reorders (engine fx_move); double-click opens the effect window titled "Reverb — Insert 2"; insert-wide switch; undo/redo of each; parameter display formats (Hz/kHz, ms, dB, %, note values for delay); document round trip with fx on two inserts; unknown type in a document → empty slot + hint; New project clears all slots in the engine.
- [ ] Step 2–4: implement → GREEN (`flutter analyze` clean, full `flutter test`, `flutter build windows --debug`). Step 5: commit `feat(app): mixer effect slots and plugin windows`.

### Task 3: Manual check

- [ ] Build; with a playing pattern load Reverb and Delay on the routed insert and Limiter on Master, screenshot Mixer + an effect window in Lab White and Smoke (use screenshots of the Musian window only; no keystrokes to other apps). Fix anything found; commit `fix(app): effect slots polish` if needed.
