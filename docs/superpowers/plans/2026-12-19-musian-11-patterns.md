# Musian 11 — Patterns and pattern clips Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's core song workflow: many patterns (each with its own steps and Piano Roll notes for every channel), a pattern selector in the toolbar, and pattern clips painted on the Playlist so SONG mode plays the arrangement (intro, verso, refrão…).

**Architecture:** Engine: the pattern snapshot becomes a set of patterns `pattern[id] = {length, per-channel steps, per-channel notes}`; channels stay global (FL: the Channel Rack is shared, patterns hold the data). PAT mode loops the *current* pattern (as today). SONG mode: the timeline holds, besides audio clips, pattern clips `{track, patternId, start, length, offset}`; the sequencer schedules each pattern clip's steps/notes within the clip window (clipped at the clip end, looping the pattern if the clip is longer, notes cut at the clip end with the normal 10 ms release). Snapshots are immutable and published/retired like today. App: patterns live in a `patternsProvider`; the existing channel steps/notes move under the current pattern; toolbar "Pattern N ▾" picker; Playlist gets pattern clips (painted with the pattern colour, named), drawn and edited with the same tools as audio clips.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md (§ pattern concepts lines ~113–122, toolbar Pattern selector, Patterns menu, F2/F4, Playlist pattern clips, Picker panel).

## Global Constraints

- Up to 999 patterns, ids stable; default "Pattern 1" exists in a new project. Each pattern: name (default "Pattern N"), colour (palette index, cycles), length in steps (default 16, 1..512 — the existing per-project pattern length becomes per-pattern), per-channel steps and notes. Swing stays global.
- Toolbar picker "Pattern N ▾": click opens a list (all patterns + "Novo pattern"); mouse wheel over it changes pattern; F4 = next empty pattern (creates one if none); F2 with the picker focused or via Patterns menu = rename; Patterns menu: Novo (F4), Renomear (F2), Clonar, Apagar.
- Switching pattern changes what the Channel Rack and Piano Roll show and edit (FL). Adding a channel adds it (empty) to all patterns; deleting a channel removes its data from all patterns (undoable, restores all).
- Playlist pattern clips: with the Draw/Paint tool, left-click on an empty spot of a track paints a clip of the *current* pattern with its length (snap applies); clips show the pattern name and colour; move/resize/slice/delete/mute/duplicate work like audio clips; resize longer loops the pattern; "Make unique" in the clip right-click menu clones the pattern for that clip only. Audio and pattern clips can share a track.
- Editing a pattern updates every clip of it (they reference, not copy).
- SONG plays pattern clips sample-accurately with the transport; PAT mode loops the current pattern only (unchanged). Metronome, swing, synth and sampler channels all work through pattern clips.
- `.musian`: `patterns:[{id,name,colorIndex,length,channels:[{channel,steps,notes}]}]`, `currentPattern`, track clips gain `{type:"pattern", pattern, start, length, offset, muted}`; old files (channels with steps/notes, no patterns) load into "Pattern 1". Version stays 1.
- Every edit undoable. Desktop look only, both themes, hints in Portuguese. No GUI automation for checks (ask the user). Never push unless asked.

## Review Focus

1. A pattern clip that starts mid-pattern (offset) or is cut short plays exactly the steps/notes inside its window; notes crossing the clip end release there.
2. Loop playback of SONG over a region crossing pattern clip boundaries doesn't double-trigger or drop the first step.
3. Deleting a pattern that has clips: clips removed too (undo restores both).
4. Old project files load with their steps/notes intact in Pattern 1.
5. Switching pattern while playing in PAT mode switches at the next block without stuck notes.

---

### Task 1: Engine multi-pattern data and pattern clips

**Files:** modify `engine/src/core/sequencer.{h,cpp}`, `engine/src/core/timeline.{h,cpp}`, `engine/src/engine.{h,cpp}`, C API header + implementation; tests extend `sequencer_test.cpp`, `notes_test.cpp`, `timeline_test.cpp`, `engine_api_test.cpp`.

**Interfaces (C API):** `int musian_pattern_create(musian_engine*)` → id or −1; `int musian_pattern_delete(…, int id)`; `int musian_pattern_select(…, int id)` (current pattern for PAT mode and for the existing step/notes/length setters, which now act on the *current* pattern — keep their signatures); `int musian_pattern_set_length(…, int id, int steps)`; `int musian_set_step_in(…, int pattern, int ch, int step, int on)`, `int musian_set_channel_notes_in(…, int pattern, int ch, const notes…, int count)` (explicit-pattern variants used by load/undo); `int musian_add_pattern_clip(…, int track, int pattern, int64 startFrame, int64 lengthFrames, int64 offsetFrames)` → clip id; region/mute/remove use the existing clip calls. Document all in the report.

- [ ] Step 1 (RED): two patterns with different steps; PAT plays only the selected one; selecting the other while playing switches next block with no stuck notes; SONG with clips of P1 at bar 1 and P2 at bar 2 triggers the right steps at exact frames; clip offset half a pattern starts mid-pattern; clip longer than the pattern loops it; clip cut mid-note releases the note at the clip end; muted clip silent; deleting a pattern removes its clips; loop region across clip boundaries no double/missed first step; synth channel through a pattern clip; swing applies; existing tests still pass (default pattern 1 behaves as before).
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): multiple patterns and pattern clips`.

### Task 2: App patterns, picker, Playlist pattern clips, save/undo

**Files:** create `app/lib/state/patterns.dart`; modify `app/lib/state/channel_rack.dart` (steps/notes per pattern; current pattern view), `app/lib/state/notes.dart`/Piano Roll state, `app/lib/state/project_state.dart` (pattern clips in tracks), Playlist UI (paint/move/resize/slice/delete/mute/duplicate pattern clips; "Make unique"), `app/lib/ui/shell/toolbar.dart` (picker), menu bar Patterns menu, desktop_shell shortcuts (F4; F2 when picker focused), `app/lib/engine/*`, `app/lib/project/document.dart` + replay, history commands. Tests `app/test/patterns_test.dart`, extend playlist/document tests.

- [ ] Step 1 (RED, FakeEngine): new project has "Pattern 1"; F4 creates "Pattern 2" and selects it, Channel Rack shows empty steps; steps/notes edited in P2 don't change P1; picker list + wheel switch; rename via F2; clone copies data; delete pattern with clips removes them (undo restores both); paint a P2 clip on Track 1 at bar 2 → engine add_pattern_clip with frames from BPM; resize/move/slice/mute/duplicate/delete pattern clips with undo; Make unique creates "Pattern 2 #2" for that clip; adding a channel adds it to all patterns; deleting a channel and undo restores its data in every pattern; document round trip with patterns + pattern clips; old document loads into Pattern 1.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): patterns, pattern picker and Playlist pattern clips`.
