# Musian 22 — Playlist extras: markers, time signature, tempo automation, track tools Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL Playlist extras (guide §9.1, §9.3, §9.4): **markers** (Alt+T) — section markers, time-signature change markers, loop markers (loop region), jump-to-marker; **time signature** (project default 4/4, changes at markers; ruler, grid shading, bar numbering, metronome accents and snap follow it); **tempo automation** (an automation clip targeting project tempo: song tempo changes over time, honoured by playback, export, metronome and time display); **track tools** — rename, color, mute, lock, group/collapse tracks (Shift+G… FL "group" of tracks), insert/remove time (Ctrl+Insert / Ctrl+Delete on a ruler selection, Ctrl+drag on ruler selects); clip tools — Paint (B), Slip Edit (S, moves content inside the clip), duplicate (Ctrl+B), Make unique from the clip menu.

**Architecture:** Engine: a **tempo map** — immutable snapshot of tempo points (tick, bpm, curve linear/step) built from the tempo automation clip; tick↔frame conversion through the map (prefix-integrated segments, binary search, no allocation on the audio thread); everything that converts ticks to frames (sequencer, song clips, automation, NoteFx timing, metronome, loop region, export length, seek, position readout) goes through it. Constant map (no tempo clip) must give bit-identical output to today (golden). Audio clips: stretched clips (stretch to project BPM default) follow the local tempo (ratio = localBpm / originalBpm evaluated per block); non-stretched audio plays at native speed. Time signature: engine metronome accent uses a bar map (signature changes at ticks) — `musian_set_time_signatures(e, const MusianTimeSig*, n)` (tick, num, den); default 4/4. Loop region: `musian_set_loop_region(e, startTick, endTick)` (0,0 = none) — check existing loop support first and reuse. App: markers stored in the arrangement (`.musian`), rendered in the ruler, Alt+T adds at playhead, right-click marker menu (rename, type: section / time signature / loop start-end, delete), double-click jumps; tempo automation via "Automatizar tempo" on the tempo display (creates an automation clip with target tempo, range 10–522 BPM like FL); track header menu (rename, color, mute, lock — locked tracks reject edits, group: collapse selected tracks under a parent row); playlist tools enum extended with paint and slip; Ctrl+B duplicate selection after itself; insert/remove time shifts clips, markers, automation points and tempo points; Make unique clones the clip's pattern. All undoable, one step per gesture.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §9.

## Global Constraints

- No tempo clip + 4/4 ⇒ bit-identical output to today (golden renders, existing tests untouched).
- Export == realtime with tempo changes; block-size independent; no allocation/locks/I/O on the audio thread.
- Tempo range 10–522 BPM; tempo points snap like other automation; tempo change mid-note does not retrigger notes.
- Every edit undoable as one step; `.musian` stores markers, signatures, track props, tempo clip; old files → defaults.
- MSVC /W4 /WX clean; desktop look only, both themes (Lab White, Smoke), Portuguese labels/hints; no GUI automation; never push unless asked.

## Review Focus

1. Tempo ramp 120→60 over 4 bars: a note at bar 5 starts at the analytically integrated time (±1 frame), realtime == export, seek into the ramp lands on the right frame.
2. 7/8 then 4/4 marker: ruler bar numbers, snap to bar, metronome accents and the position readout agree.
3. Stretched audio clip across a tempo change stays in sync with the grid; non-stretched audio keeps its speed.
4. Ctrl+Delete over a range containing a marker, half a clip and tempo points: clip split/shortened consistently, marker removed, tempo map shifted; undo restores exactly.
5. Locked track rejects draw/paint/delete/slip/drag but still plays; group collapse keeps clips playing.

---

### Task 1: Engine tempo map, time signatures, loop region

**Files:** create `engine/src/core/tempo_map.h` (+ .cpp if needed); modify sequencer/engine/metronome/automation/sampler stretch, C API header + impl; tests `engine/tests/tempo_map_test.cpp`.

- [ ] Step 1 (RED): golden defaults; ramp integration (Review Focus 1); step tempo change; seek into ramp; export == realtime across block sizes; metronome accents with 7/8→4/4; stretched vs non-stretched audio across a tempo change; NoteFx/automation timing through the map; loop region wraps; API validation (bpm range, sorted points).
- [ ] Steps 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`; SynthPerf.SixteenHighVoicesAdditive is known timing-flaky). Step 5: commit `feat(engine): tempo map, time signatures and loop region`.

### Task 2: App markers, signatures, tempo automation, track and clip tools

**Files:** create `app/lib/state/markers.dart`, `app/lib/ui/playlist/marker_strip.dart`, `app/lib/ui/playlist/track_menu.dart`; modify playlist.dart, ruler.dart, grid.dart, track_header.dart, tool_strip.dart, clip_view.dart, playlist_view.dart (tools), transport/tempo display, document/replay, engine bindings + FakeEngine, history. Tests `app/test/playlist_extras_test.dart`.

- [ ] Step 1 (RED, FakeEngine): markers add/rename/type/delete/jump + Alt+T; signature markers drive ruler/grid/snap; tempo automation clip creation, publishes tempo map; track rename/color/mute/lock/group; lock rejects edits; Paint and Slip tools; Ctrl+B; Ctrl+drag ruler selection + Ctrl+Insert/Ctrl+Delete (Review Focus 4); Make unique; every command one undo step; document round trip; old document → defaults. Shortcuts scoped to Playlist focus, no clash with Piano Roll / Channel Rack shortcuts.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): playlist markers, time signatures, tempo automation and track tools`.
