# Musian 09 — Mixer sends and sidechain Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL-style routing between Mixer inserts: every insert can send a post-fader copy to any other insert with its own level (shared reverb), the Master link can be turned off, and a "sidechain" link (level 0, silent) feeds the Compressor's sidechain input so a kick can duck an 808.

**Architecture:** Engine: the mixer keeps a routing matrix `send[src][dst]` (level 0..1.25, plus a `sidechainOnly` flag) and a per-insert `toMaster` flag (default on, Master itself excluded). Each block it processes inserts in a topological order computed on the control thread whenever routing changes (published as an immutable snapshot, like the existing ones); a link that would create a cycle is refused (−1). After an insert's chain + fader/pan, its output is added to each destination's input with a 10 ms ramped gain; sidechain-only links instead copy the post-fader signal into the destination's per-insert sidechain buffer. Effects receive an optional sidechain buffer pointer; the Compressor gets a "Sidechain" parameter (off / on) and, when on, detects on the sidechain buffer instead of its own input. App: FL interaction — select a source insert, then on each other strip a small "send" knob/arrow at the bottom: click toggles a send (level 100 %), right-click menu "Sidechain para esta faixa", drag the knob for the level; Master link toggled the same way on the Master strip; routing cables drawn as small arrows between strips like FL.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; master feature list docs/reference/FL_Studio_2026_guia_completo.md §10.4 (Roteamento).

## Global Constraints

- Inserts 0 (Master) .. 32. Sends only between inserts 1..32 and from them to Master; Master sends nowhere. A send to self or one that creates a cycle (A→B→A, also through longer paths, sidechain links included) is refused: engine returns −1, app shows hint "Esse envio criaria um loop".
- Send level 0..1.25 (default 1.0 = 0 dB), applied post-fader/pan; 10 ms ramps on level change, on add and on remove (no clicks).
- `toMaster` default on for 1..32. Turning it off with no other send leaves the insert silent (FL behaviour) — the strip shows no output arrow.
- Sidechain link: carries no audio to the destination's input; only fills the destination's sidechain buffer (sum of all sidechain sources, post-fader). Compressor param "Sidechain" (off/on, default off) — when on and the buffer is empty the compressor detects silence (no gain reduction).
- Topological order recomputed on the control thread only; audio thread reads the snapshot; no allocation, locks or I/O on the audio thread; per-insert sidechain buffers preallocated (kMaxBlock stereo).
- Meters stay per insert as today (post-fader of the insert itself).
- App visuals: FL-like — when an insert is selected, the other strips show at the bottom a send knob (purple, flat) if linked or a small arrow button if not; links from the selected insert drawn as arrows; sidechain shown as a dashed arrow / "SC" label. Desktop look only, hints in Portuguese, both themes (Lab White, Smoke).
- Every routing edit (add/remove send, level on mouse-up, sidechain, toMaster) is undoable; all saved in `.musian` (InsertDoc optional `"sends":[{"to","level","sidechain"}]` and `"toMaster"`; still version 1; invalid/cyclic links in a file are skipped with a hint).
- Ctrl+L keeps routing channels (not inserts) as today.
- Never push unless the user asks.

## Review Focus

1. Cycles through mixed send + sidechain paths are refused; removing a link then adding the reverse works.
2. Toggling a send or toMaster while playing is click-free (ramp), including removing the last route.
3. Deep chains (1→2→3→…→32→Master) process in one block with correct latency-free summing.
4. Kick on insert 1 sidechained to a Compressor on insert 2 (808) produces gain reduction only when the kick plays; with insert 1 muted the reduction stops (muted source = silent sidechain).
5. Save → open restores every send, level, sidechain flag and toMaster; New clears them.

---

### Task 1: Engine routing matrix, topological order, sidechain

**Files:** modify `engine/src/core/mixer.{h,cpp}`, `engine/src/fx/{effect.h,compressor.*}`, `engine/src/engine.{h,cpp}`, `engine/include/musian/musian_engine.h`, C API implementation; tests extend `engine/tests/mixer_test.cpp`, `fx_test.cpp`, `engine_api_test.cpp`.

**Interfaces (C API):** `int musian_mixer_send(musian_engine*, int src, int dst, float level /*<0 removes*/, int sidechain)`; `int musian_mixer_to_master(musian_engine*, int insert, int on)`; all return 0 ok / −1 bad args or cycle. Compressor param index for "Sidechain" appended after existing params (document the index in the report).

- [ ] Step 1 (RED): send 1→2 at 1.0 with 2 having a gain-only path → insert 2 output contains insert 1's signal once (and Master gets it twice when 1 also goes to Master); level 0.5 halves it; self-send and 1→2→1 refused (−1), also 1→2 send + 2→1 sidechain refused; chain 1→2→…→32→Master correct in one block; toMaster off silences insert 1 at Master; ramp: step change produces bounded sample delta; sidechain link adds nothing to the destination's audio; compressor with Sidechain on reduces gain on a steady tone only while the sidechain source plays, none when the source is muted; no allocation during process with routing changes in flight; C API bad args.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): mixer sends, master link and compressor sidechain`.

### Task 2: App routing UI, save and undo

**Files:** modify `app/lib/state/mixer.dart` (InsertModel `sends`, `toMaster`; cycle check mirroring the engine before calling it), `app/lib/ui/mixer/*` (send knob/arrow per strip relative to the selected insert, arrows, SC label, Master link toggle), `app/lib/state/effects.dart` (Compressor "Sidechain" param), `app/lib/engine/*` (FFI + EngineApi + FakeEngine), `app/lib/project/document.dart` + replay, history commands. Tests `app/test/mixer_routing_test.dart`, extend `project_document_test.dart`.

- [ ] Step 1 (RED, FakeEngine): with Insert 1 selected, clicking Insert 3's send arrow → engine send(1,3,1.0,0) and the knob appears; dragging it to 50 % on mouse-up is one undo step; right-click → "Sidechain para esta faixa" → send(1,3,0,1) and the SC label shows; clicking again removes (send level <0); creating 3→1 afterwards is refused with hint "Esse envio criaria um loop" and the engine is not called; toMaster toggle on Master strip for the selected insert; undo/redo of each; Compressor window shows "Sidechain" switch; document round trip with sends/sidechain/toMaster; cyclic link in a file skipped with hint; New clears all routes in the engine.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`). Step 5: commit `feat(app): mixer sends and sidechain routing`.

Visual check is NOT automated (memory: no GUI automation without asking); the controller asks the user to look.
