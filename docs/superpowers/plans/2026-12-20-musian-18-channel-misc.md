# Musian 18 — Channel Misc: arpeggiator, echo/fat, time, tracking, levels Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish FL's channel Miscellaneous tab (guide §11.3) beyond plan 16's polyphony/cut groups: **Levels adjustment** (pan, volume, Mod X, Mod Y offsets), **Time** (gate, shift, per-channel swing), **Arpeggiator** (direction, speed, gate, range, chord, repeat), **Echo delay / Fat mode** (echoes count, time, feedback, pan, Mod X/pitch variation, ping-pong) and **Tracking** (key and velocity → volume, pan, Mod X, Mod Y).

**Architecture:** Engine: a per-channel `NoteFx` stage between the event sources (steps, piano-roll notes, live/record input) and the generator (sampler or synth). It turns each incoming note into the outgoing note stream, sample-accurately, in this order: Time (shift delays onset by `shift` 0..1 of a step; gate 0 = off, else caps length to gate × step length; channel swing 0..1 applies to steps only, combined with pattern swing as max(pattern, channel)) → Arpeggiator (off by default; when on, held notes + optional chord (none, major, minor, sus4, 7, m7, maj7, dim, aug) expand into a sequence: direction up, down, up-down (bounce), down-up, random (seeded per pattern position so export = realtime), speed in steps (1/64..1 bar), gate 0..1, range 1..4 octaves, repeat 1..8) → Echo (0..10 echoes, time in steps 1/64..1 bar, feedback = velocity factor per echo 0..1, pan variation −1..1 alternating if ping-pong, Mod X variation −1..1 (sampler), pitch variation ±12 semitones per echo; fat mode = time 0 → stacked copies, pitch/pan spread). Generated notes are ordinary notes for the generator (velocity, pan, pitch fields), scheduled through a preallocated per-channel event ring (capacity 1024; overflow drops newest and counts it, reported via a counter). Tracking: per channel `keyTrack{vol,pan,modX,modY} −1..1` (relative to root/C5 72, ±1 = full range across ±4 octaves) and `velTrack{vol,pan,modX,modY} −1..1` (default vol=1 for velocity→volume = today, others 0) applied per voice in the sampler; for synth channels key/vel tracking of volume and pan only. Levels: `levelPan −1..1, levelVol 0..2 (×), levelModX/Y −1..1` added to the channel's pan/vol/modX/modY (relative offsets, automatable — new automation kinds). Params via the existing `musian_channel_sampler_param` id space extended (ids documented), and for synth channels via a new `musian_channel_misc_param` that applies to both kinds (preferred single API for NoteFx/levels/tracking — implementer chooses one and documents it). App: Misc tab (both sampler and synth channels — synth channels get a Misc tab in their synth window or a small Channel settings window with only Misc; pick the simpler consistent option and document) with sections Levels, Time, Arpeggiator, Echo/Fat, Tracking, Polyphony, Cut groups, FL-like layout, flat purple knobs, desktop-style menus.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §11.3.

## Global Constraints

- Defaults reproduce today's output bit-identically for sampler and synth channels (golden renders for both).
- NoteFx is deterministic: export render equals realtime render, independent of block size; arp "random" uses a seeded RNG keyed on song position.
- Arpeggiator follows held notes: chords played (piano roll overlap or steps on the same frame) form the held set; releasing a note removes it at the next arp step; one-step steps act as notes held for one step.
- Echoes of a note never outlive the song stop/seek: stop clears pending NoteFx events (with release, no click); seek/loop jump clears too.
- Recording (plan 14) records the incoming notes, not the arpeggiated/echoed ones; export renders the processed stream.
- Everything undoable (one step per gesture), saved in `.musian` per channel `misc:{…}` (optional, old files → defaults), Levels pan/vol/Mod X/Mod Y automatable.
- No allocation/locks/I/O on the audio thread; MSVC /WX clean; desktop look only, both themes, Portuguese hints; no GUI automation; never push unless asked.

## Review Focus

1. Arp with a 3-note chord, speed 1/16, range 2, up-down: exact note order and onsets across a pattern loop boundary.
2. Echo feedback 1.0 with 10 echoes on a dense pattern: event ring never overflows silently at default BPM (counter tested), CPU bounded.
3. Gate shorter than the declick/volume-envelope release still ends without a click; shift near 1.0 crossing the pattern end wraps to the next loop correctly.
4. Tempo change while an arp/echo sequence is pending: later events follow the new tempo, no burst.
5. Mono/porta and cut groups (plan 16) still apply to the generated notes (arp in mono = glide between arp notes).

---

### Task 1: Engine NoteFx, tracking and levels

**Files:** create `engine/src/core/note_fx.{h,cpp}`; modify `engine/src/core/sampler.{h,cpp}`, synth channel path, `engine/src/engine.{h,cpp}` (event routing, stop/seek clears, automation kinds), C API header + impl; tests `engine/tests/note_fx_test.cpp` (unique temp folders).

**Interfaces:** document the chosen C API (param ids, ranges, defaults), automation kind ids for level pan/vol/Mod X/Mod Y, and `int musian_channel_notefx_dropped(MusianEngine*, int ch)` (dropped-event counter).

- [ ] Step 1 (RED): golden defaults (sampler + synth); shift/gate/channel swing exact onsets and lengths; arp each direction incl. random determinism, speed, gate, range, chord types, repeat, held-set changes, loop boundary; echo count/time/feedback/pan ping-pong/pitch/Mod X variation; fat mode stacking; stop/seek clears pending events without click; export == realtime across odd block sizes; ring overflow counter; tempo change mid-sequence; mono/porta + cut groups on generated notes; key/velocity tracking per target (sampler) and vol/pan (synth); levels offsets + automation kinds; C API validation.
- [ ] Steps 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`; SynthPerf.SixteenHighVoicesAdditive is known timing-flaky under -j8). Step 5: commit `feat(engine): channel arpeggiator, echo, time, tracking and levels`.

### Task 2: App Misc sections

**Files:** create `app/lib/ui/channel_settings/misc_sections.dart` (Levels, Time, Arpeggiator, Echo/Fat, Tracking); modify the Misc tab (plan 16), synth channel access to Misc (as documented by Task 1/2), channel_rack state (apply/set + undo), engine bindings + FakeEngine, document + replay, automation menu (level kinds). Tests `app/test/channel_misc_test.dart`.

- [ ] Step 1 (RED, FakeEngine): each section's controls send their params and are one undo step per drag; arp direction buttons, chord menu (desktop style), range/repeat steppers; echo knobs + ping-pong toggle + fat mode; tracking key/vel knobs per target (synth channels show only vol/pan); levels knobs with "Criar clipe de automação"; synth channels can open Misc; document round trip; old document → defaults; replay sends only non-defaults.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): channel misc sections`.
