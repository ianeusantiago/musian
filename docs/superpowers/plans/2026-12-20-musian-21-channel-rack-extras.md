# Musian 21 — Channel Rack extras: Graph Editor, Layer channels, menus, groups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL Channel Rack extras (guide §7.1, §7.2, §7.4–7.7): the **Graph Editor** (Ctrl+K) with per-step bars for Note, Velocity, Release, Fine Pitch (±100 cents), Mod X, Mod Y, Shift, Pan and Rep (repeat/roll); **Layer channels** (one channel that triggers several); the row LED behaviours (click mute, right-click/Ctrl+click solo, Shift lock, Alt mutes the group); the **channel menu** (Piano roll, Graph editor, rename/color, load sample, Cut self, clone, delete, fill each 2/4/8 steps, rotate left/right, insert/replace channel); the **Channel Rack menu** (add, select unused, clone Alt+C, delete Alt+Del, move up/down, sort by color/name/mixer track/type, group Alt+G with group filter, transpose selection).

**Architecture:** Engine: a step becomes a full event carrying the plan-20 per-note properties: `StepEx { on, pitch (default root 72), velocity, release, finePitch, modX, modY, pan, shift 0..1 (fraction of a step, delays onset), rep 0..N (FL "Rep": the step plays as N evenly spaced hits inside the step — 0/1 = one hit; ids documented: rep values 0..8) }`, set via new `musian_set_step_ex(_in)` (packed versioned struct like MusianNoteEx); old `musian_set_step(_in)` keeps working with defaults. Steps keep no duration (one-step notes as today). Layer channel: new channel kind `layer` with a list of child channel ids; a note-on/step on the layer triggers all children (each child applies its own NoteFx/params; the layer has no audio of its own; cycles rejected); `musian_add_layer_channel` / `musian_set_layer_children`. Swing: keep plan 18's rule max(pattern swing, channel swing) — FL multiplies, but switching would change existing projects; documented decision. App: Graph Editor as a lane panel under the step grid (one property at a time, tabs Note/Vel/Rel/Fine/ModX/ModY/Shift/Pan/Rep), drag bars, right-drag ramp, Alt+click reset, one undo per gesture; Note lane edits step pitch (shown as note name). Row LED gestures per §7.2. Channel menu and Channel Rack menu (desktop-style menus), channel groups (named, filter dropdown "Todos" / group names, Alt+G groups selected), sort commands, transpose selected channels' steps/notes ±semitones/octave, fill each N steps, rotate steps. `.musian`: steps store new fields only when non-default; layer channels and groups saved; old files → defaults.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §7.

## Global Constraints

- Defaults reproduce today's output bit-identically (golden renders); old step API = defaults.
- Rep hits are evenly spaced inside the step (k × stepLen / N) with the same properties; shift delays the whole step (applied after swing).
- Layer: no recursion (cycle rejected with −2), deleting a child removes it from layers, layer mute mutes its triggers, solo on a layer solos its children; layers have no mixer insert of their own.
- Mute/solo/lock rules: solo = only that channel audible (others muted visually as FL), Shift-click locks a channel out of solo/mute toggles; Alt-click mutes all channels of the current group filter.
- Every command undoable as one step; channel ids never reused; export == realtime; no allocation/locks/I/O on the audio thread; MSVC /W4 /WX clean.
- Desktop look only, both themes, Portuguese labels/hints; no GUI automation; never push unless asked.

## Review Focus

1. Rep 4 on a step at 140 BPM with swing: hits evenly spaced within the (swung, shifted) step, never spilling into the next step.
2. Layer containing a mono/porta child (plan 16) and a NoteFx-arp child (plan 18): each child behaves as if triggered directly.
3. Delete a channel that is a layer child, then undo: the layer's child list is restored exactly.
4. Sort/move/group commands keep channel ids and mixer routing; undo restores order exactly.
5. Graph Editor Note lane with snap-to-scale (plan 19) off/on — Note lane values are free (no scale snapping) — document.

---

### Task 1: Engine step properties and Layer channels

**Files:** modify `engine/src/core/sampler.h` (step storage), `engine/src/core/sequencer.h`, `engine/src/engine.{h,cpp}`, synth/note routing, C API header + impl; tests `engine/tests/step_props_test.cpp`, `engine/tests/layer_test.cpp`.

- [ ] Step 1 (RED): golden defaults; old API; each step property's effect (pitch, velocity, release, fine, modX/modY, pan), shift onset, rep spacing incl. swing, export == realtime; layer triggers children, cycles rejected, child delete, mute/solo through layer, NoteFx/mono children; struct size/offset static_asserts.
- [ ] Steps 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`; SynthPerf.SixteenHighVoicesAdditive is known timing-flaky under -j8). Step 5: commit `feat(engine): step properties and layer channels`.

### Task 2: App Graph Editor, LED gestures, menus, groups, layers

**Files:** create `app/lib/ui/channel_rack/graph_editor.dart`, `app/lib/ui/channel_rack/rack_menus.dart`, `app/lib/state/channel_groups.dart`; modify channel_rack.dart (state + commands), channel_row.dart, step_button.dart, document/replay, engine bindings + FakeEngine, history. Tests `app/test/channel_rack_extras_test.dart`.

- [ ] Step 1 (RED, FakeEngine): Ctrl+K and menu open the Graph Editor; each lane edits its property with drag/right-drag ramp/Alt reset, one undo per gesture; LED click/right-click/Ctrl-click/Shift/Alt behaviours; every channel-menu and rack-menu command works and is one undo step (clone keeps settings/steps/notes with a new id; fill each 2/4/8; rotate; transpose; sort variants; move; select unused; delete); groups + filter + Alt+G; add Layer channel, choose children, layer triggers in FakeEngine; document round trip; old document → defaults.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): graph editor, layer channels, channel rack menus and groups`.
