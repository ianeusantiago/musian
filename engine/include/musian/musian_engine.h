/* Musian engine C API. Pure C; consumed via dart:ffi. No exceptions escape:
   on internal failure int functions return <0 (int64 -1), voids do nothing.

   Threading / lifetime contract (caller's responsibility):
   - Control calls (everything except musian_load_clip) must be serialized by
     the caller: do not call them concurrently from several threads. In
     particular musian_render_offline must not race musian_start_device /
     musian_stop_device; the engine only guards the render-vs-running-device
     case, not concurrent control calls.
   - musian_load_clip may run on another thread (it decodes synchronously and
     can take seconds); the engine guards its timeline internally.
   - The engine must outlive every in-flight musian_load_clip: never call
     musian_destroy until all load_clip calls on it have returned. */
#ifndef MUSIAN_ENGINE_H
#define MUSIAN_ENGINE_H

#include <stdint.h>

#if defined(_WIN32) && defined(MUSIAN_BUILDING_DLL)
#define MUSIAN_API __declspec(dllexport)
#elif defined(_WIN32) && defined(MUSIAN_ENGINE_SHARED_IMPORT)
#define MUSIAN_API __declspec(dllimport)
#elif defined(__GNUC__) || defined(__clang__)
#define MUSIAN_API __attribute__((visibility("default")))
#else
#define MUSIAN_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MusianEngine MusianEngine;

MUSIAN_API MusianEngine* musian_create(int sample_rate);
MUSIAN_API void musian_destroy(MusianEngine* e);
/* 0 ok, maybe on a substitute (musian_output_info); <0 no output opened (no device on host builds -> -1). */
MUSIAN_API int musian_start_device(MusianEngine* e);
MUSIAN_API void musian_stop_device(MusianEngine* e);
/* 1 when the device is open and running healthily; 0 otherwise (none, or died). */
MUSIAN_API int musian_device_healthy(MusianEngine* e);

/* ---- Audio output ----
   The sample rate is the engine's, fixed by musian_create: changing it takes a
   new engine (the app: at the next start). In shared mode Windows converts it
   to the device's rate; the other two modes need a device at the engine rate. */
enum {
  MUSIAN_OUTPUT_SHARED = 0,      /* mixed by Windows, any rate */
  MUSIAN_OUTPUT_LOW_LATENCY = 1, /* mixed by Windows with a short period */
  MUSIAN_OUTPUT_EXCLUSIVE = 2    /* the device for this program alone */
};
/* Why an output was refused. */
enum {
  MUSIAN_OUTPUT_BAD_ARGS = -1,
  MUSIAN_OUTPUT_MISSING = -2,     /* unplugged, disabled, or no device at all */
  MUSIAN_OUTPUT_IN_USE = -3,      /* taken by another program */
  MUSIAN_OUTPUT_NOT_ALLOWED = -4, /* Windows forbids exclusive use of it */
  MUSIAN_OUTPUT_MODE = -5,        /* the device does not have this mode */
  MUSIAN_OUTPUT_RATE = -6,        /* not at the engine's rate in this mode */
  MUSIAN_OUTPUT_RECORDING = -7,   /* a take is running or just ending: stop it, or try again */
  MUSIAN_OUTPUT_FAILED = -8
};
/* count re-reads the active outputs (-1 null engine); info indexes that list:
   UTF-8 id and name copied with truncation + NUL, is_default (1 = the Windows
   default), mix_rate (Hz Windows runs it at, 0 unknown). 0 ok, -1 bad index. */
MUSIAN_API int musian_output_device_count(MusianEngine* e);
MUSIAN_API int musian_output_device_info(MusianEngine* e, int index, char* id_buf, int id_len, char* name_buf,
                                         int name_len, int* is_default, int* mix_rate);
/* Buffer sizes offered in a mode, in frames: min..max in steps (step 0 = only
   one size), and the one used for 0. */
typedef struct MusianOutputCaps {
  int32_t min_frames, max_frames, step_frames, default_frames;
  int32_t rates; /* engine rates that work: bits 0..3 = 44100, 48000, 88200, 96000 */
} MusianOutputCaps;
/* device_id null = the Windows default. 0, or the MUSIAN_OUTPUT_* that choosing
   the mode would give (rates is filled when known). Asks the driver, a few ms
   to some 100 ms: call it when a device or mode is shown, not every frame. */
MUSIAN_API int musian_output_caps(MusianEngine* e, const char* device_id_utf8, int mode, MusianOutputCaps* out);
/* device_id null = follow the Windows default. buffer_frames 0 = the mode's
   default, else rounded to a size the device offers (musian_output_info tells
   which). Before musian_start_device: only kept, 0; if it cannot be opened then,
   a substitute plays (state 2). While running: switches at once, playback goes
   on. A MUSIAN_OUTPUT_* error leaves the previous choice in force and playing.
   Blocks while the device opens (up to some 100 ms). */
MUSIAN_API int musian_set_output(MusianEngine* e, const char* device_id_utf8, int mode, int buffer_frames);
/* Call about once a second. While any output can play, one does: the chosen one,
   the same device in shared mode, the Windows default, any other. One that
   does not play, or stops twice within its first 2 s of sound, comes after all
   those that did not fail. Goes back to the chosen device when it returns,
   after 1, 2, 4 .. 60 polls while it is refused; one that opened and did not
   play waits for the outputs to change or for musian_set_output. Follows the
   Windows default. Leaving an output that plays waits for a running take to
   end. 1 = the output changed (read musian_output_info), 0 = no change,
   -1 null engine. Does nothing after musian_stop_device. */
MUSIAN_API int musian_output_poll(MusianEngine* e);
typedef struct MusianOutputInfo {
  int32_t state;  /* 0 stopped, 1 the chosen output plays, 2 a substitute plays, 3 no output (still trying) */
  int32_t reason; /* states 2 and 3: MUSIAN_OUTPUT_*, why the chosen one does not play; else 0 */
  int32_t mode;
  int32_t buffer_frames;  /* as granted */
  int32_t latency_frames; /* measured, from rendering to the output; 0 = not measured yet */
  int32_t sample_rate;    /* the engine's */
} MusianOutputInfo;
/* id/name of the device playing ("" in states 0 and 3); each may be null. 0 / -1 null engine. */
MUSIAN_API int musian_output_info(MusianEngine* e, MusianOutputInfo* out, char* id_buf, int id_len, char* name_buf,
                                  int name_len);

/* Returns a positive track id. */
MUSIAN_API int musian_add_track(MusianEngine* e);
/* Clip id (>0), -1 if start_frame < 0, -LoadError (-1 not found, -2 unsupported, -3 corrupt), or -100 unknown track. */
MUSIAN_API int musian_load_clip(MusianEngine* e, int track_id, const char* path, int64_t start_frame);
/* 0 ok; -1 unknown clip or start < 0; -100 unknown track. */
MUSIAN_API int musian_move_clip(MusianEngine* e, int clip_id, int track_id, int64_t start_frame);
MUSIAN_API int musian_remove_clip(MusianEngine* e, int clip_id);
/* Frames, or -1 if unknown. */
MUSIAN_API int64_t musian_clip_length(MusianEngine* e, int clip_id);
/* Writes bins pairs (min,max) of mono (L+R)/2; returns bins written or <0. */
MUSIAN_API int musian_clip_peaks(MusianEngine* e, int clip_id, float* out_min_max, int bins);
/* Void setters silently ignore unknown track ids. */
MUSIAN_API void musian_set_track_volume(MusianEngine* e, int track_id, float v);
MUSIAN_API void musian_set_track_pan(MusianEngine* e, int track_id, float p);
MUSIAN_API void musian_set_track_mute(MusianEngine* e, int track_id, int m);
MUSIAN_API void musian_set_track_solo(MusianEngine* e, int track_id, int s);
/* 0 ok; -1 null engine; -2 refused: record mode is on and the last take is still
   being written (this waited 1.5 s for it). Nothing began and nothing changed:
   play again a little later. Never -2 with record mode off. */
MUSIAN_API int musian_play(MusianEngine* e);
MUSIAN_API void musian_stop(MusianEngine* e);
/* musian_stop, but the playhead stays where it is and automated values with it:
   a play from there goes on as if it had not stopped. */
MUSIAN_API void musian_pause(MusianEngine* e);
/* 0 ok; -1 invalid (outside 10..522 or NaN). */
MUSIAN_API int musian_set_bpm(MusianEngine* e, double bpm);
/* 0 ok; -1 invalid (start < 0 or end <= start). */
MUSIAN_API int musian_set_loop(MusianEngine* e, int64_t s, int64_t e_, int enabled);
/* The project's pan law, for tracks, channels and notes: 0 circular (equal
   power, +3 dB at the sides; the default), 1 triangular (linear, +6 dB at the
   sides). A centred sound keeps its level. 0 ok, -1 invalid. */
MUSIAN_API int musian_set_pan_law(MusianEngine* e, int law);
/* Tempo map for SONG mode (PPQ 96 ticks). Points sorted by tick (>= 0,
   coincident allowed: the later wins), bpm 10..522, curve 0 = linear ramp
   to the next point, 1 = step (hold). Before the first point its tempo holds,
   after the last its tempo holds. count 0 (or points null with count 0) =
   constant project BPM (musian_set_bpm). Timeline frames are real frames:
   convert clip ticks with musian_tick_to_frame. Synced devices (Delay, INS
   envelopes / LFOs, synth LFO) follow the local tempo, read every 64 song
   frames, and hold the last one after a stop or an export's range end (until a
   tempo change or the next play; a seek keeps it); the record count-in uses the tempo and signature where the take starts.
   0 ok, -1 invalid. */
typedef struct MusianTempoPoint {
  double tick;
  double bpm;
  int32_t curve;
} MusianTempoPoint;
MUSIAN_API int musian_set_tempo_map(MusianEngine* e, const MusianTempoPoint* points, int count);
/* Time signature changes (tick >= 0 sorted, num 1..32, den 1/2/4/8/16/32);
   each change restarts bar counting at its tick; count 0 = 4/4. The
   metronome clicks every 1/den beat and accents bar starts. 0 ok, -1 invalid. */
typedef struct MusianTimeSig {
  int64_t tick;
  int32_t num;
  int32_t den;
} MusianTimeSig;
MUSIAN_API int musian_set_time_signatures(MusianEngine* e, const MusianTimeSig* sigs, int count);
/* Loop region in ticks (converted through the tempo map, kept in sync with
   later tempo / map changes; replaces musian_set_loop's range). 0, 0 = none
   (loop off). 0 ok, -1 invalid (start < 0 or end <= start). */
MUSIAN_API int musian_set_loop_region(MusianEngine* e, int64_t start_tick, int64_t end_tick);
/* Clips keep their place in ticks: every clip (any API) is anchored to the
   ticks of its start / end under the map current when it was placed, and a
   new tempo map re-derives all clip frames in the same snapshot (one atomic
   publish). Places a clip by ticks (start >= 0) on a track; length_ticks > 0
   sets pattern / automation clip length (ignored for audio clips, whose
   length follows their buffer), <= 0 keeps it. 0 ok, -1 invalid / unknown
   clip, -100 unknown track. */
MUSIAN_API int musian_place_clip_ticks(MusianEngine* e, int clip_id, int track_id, double start_tick,
                                       double length_ticks);
/* Clip start and length in ticks. 0 ok, -1 unknown clip / null pointers. */
MUSIAN_API int musian_clip_ticks(MusianEngine* e, int clip_id, double* start_tick, double* length_ticks);
/* Conversions through the current tempo map (or the constant project BPM). */
MUSIAN_API int64_t musian_tick_to_frame(MusianEngine* e, double tick);
MUSIAN_API double musian_frame_to_tick(MusianEngine* e, int64_t frame);
/* 0-based bar containing tick under the time signatures; -1 bad handle. */
MUSIAN_API int64_t musian_bar_at_tick(MusianEngine* e, int64_t tick);
/* Sets the transport position (works while stopped or playing); 0 ok, -1 if frame < 0. */
MUSIAN_API int musian_seek(MusianEngine* e, int64_t frame);
MUSIAN_API int64_t musian_position(MusianEngine* e);
/* Metronome click on every beat (4/4) while playing; 0 ok. */
MUSIAN_API int musian_set_metronome(MusianEngine* e, int enabled);
/* Clamped to 0..1; non-finite ignored. Applies to timeline + metronome. */
MUSIAN_API void musian_set_master_volume(MusianEngine* e, float v);
/* 0 ok; -1 unknown clip or invalid (offset < 0, length < 1, offset+length > buffer frames). */
MUSIAN_API int musian_set_clip_region(MusianEngine* e, int clip_id, int64_t offset_frames, int64_t length_frames);
/* 0 ok; -1 unknown clip or gain outside 0..4 / NaN. */
MUSIAN_API int musian_set_clip_gain(MusianEngine* e, int clip_id, float gain);
/* 0 ok; -1 unknown clip. */
MUSIAN_API int musian_set_clip_mute(MusianEngine* e, int clip_id, int muted);
/* New clip id (>0, shares the decoded buffer); -1 unknown clip or start < 0; -100 unknown track.
   Under a tempo map a stretched copy may get another playable buffer at once
   (offset/length rescaled): re-read musian_clip_region before trimming it. */
MUSIAN_API int musian_duplicate_clip(MusianEngine* e, int clip_id, int track_id, int64_t start_frame);
/* Channel rack. Errors: -1 invalid argument, -100 unknown channel. */
/* Channel id (>0); decodes like musian_load_clip (-1 not found, -2 unsupported, -3 corrupt). */
MUSIAN_API int musian_add_channel(MusianEngine* e, const char* path);
/* Replaces a sampler channel's sample (decoded like musian_add_channel; keeps
   its id, settings, steps, notes and original BPM). 0 ok; -1/-2/-3 load errors
   (channel unchanged), -1 synth channel, -100 unknown channel. */
MUSIAN_API int musian_set_channel_sample(MusianEngine* e, int channel_id, const char* path);
/* 0 ok; a playing voice of the channel stops at once. */
MUSIAN_API int musian_remove_channel(MusianEngine* e, int channel_id);
/* Volume 0..1.25 (default 0.78); pan -1..1; mute/solo 0/1. */
MUSIAN_API int musian_set_channel_volume(MusianEngine* e, int channel_id, float v);
MUSIAN_API int musian_set_channel_pan(MusianEngine* e, int channel_id, float p);
MUSIAN_API int musian_set_channel_mute(MusianEngine* e, int channel_id, int m);
MUSIAN_API int musian_set_channel_solo(MusianEngine* e, int channel_id, int s);
/* Sampler channel settings (FL Channel settings). param / range / default:
   0 start offset 0..1 (0), 1 loop on 0/1 (0), 2 loop start 0..1 (0), 3 loop end
   0..1 (1), 4 ping-pong 0/1 (0), 5 declick 0 none, 1 out only 10 ms, 2
   transient 10 ms, 3 generic 20 ms, 4 smooth 100 ms, 5 crossfade 200 ms (1),
   6 reverse 0/1 (0), 7 root note MIDI 0..127 (72 = C5, plays unpitched), 8
   fine tune cents -100..100 (0), 9 pitch cents -200..200 (0; automation kind
   2 drives the same value), 10 max voices 0 = unlimited..32 (0), 11 mono 0/1
   (0), 12 porta 0/1 (0), 13 slide ms 0..2000 (0), 14 cut group 0..32 (0), 15
   cut by 0..32 (0). Integer/boolean params need whole values. Returns 0 ok,
   -1 unknown channel, -2 bad param, -3 value out of range (nothing changed). */
MUSIAN_API int musian_channel_sampler_param(MusianEngine* e, int channel_id, int param, float value);
/* Current value (pitch: the live automated value while automation targets
   it); NaN for an unknown channel or param. */
MUSIAN_API float musian_channel_sampler_get(MusianEngine* e, int channel_id, int param);
/* INS tab (sampler and Tri Osc channels; no effect on the others). target 0 pan, 1 volume, 2 Mod X (filter cutoff), 3 Mod Y
   (resonance), 4 pitch; 5 = channel filter. Envelope params (targets 1..4;
   pan has none): 0 on 0/1 (0), 1 delay, 2 attack, 3 hold, 4 decay 0..1 (0),
   5 sustain 0..1 (1), 6 release 0..1 (0), 7 attack / 8 decay / 9 release
   tension -1..1 (0), 10 amount -1..1 (0; ignored for volume; pitch 1 = +12
   semitones), 11 tempo sync 0/1 (0). Times: seconds = max * v^3 (delay/hold
   max 2 s, attack/decay/release 10 s); with tempo sync the same number is
   beats. LFO params (targets 0..4): 20 amount -1..1 (0; negative inverts the
   phase), 21 speed 0..1 (0.5; free 0.05 * 400^v Hz, synced 8 * 128^-v bars),
   22 delay / 23 attack 0..1 (0; seconds = 2 * v^3), 24 shape 0 sine, 1
   triangle, 2 square (0), 25 tempo sync 0/1 (0), 26 global 0/1 (0). Target 5:
   0 Mod X 0..1 (1; cutoff 20 * 1000^v Hz), 1 Mod Y 0..1 (0), 2 filter type
   0 Fast LP, 1 LP, 2 BP, 3 HP, 4 Notch, 5 LP x2, 6 SVF LP, 7 SVF LP x2 (0).
   Automation kinds 8 / 9 drive Mod X / Mod Y. Whole values for integer and
   boolean params. Returns 0 ok, -1 unknown channel, -2 bad target or param,
   -3 value out of range (nothing changed). */
MUSIAN_API int musian_channel_ins_param(MusianEngine* e, int channel_id, int target, int param, float value);
/* Current value (Mod X / Mod Y: the live automated value while automation
   targets it); NaN for an unknown channel, target or param. */
MUSIAN_API float musian_channel_ins_get(MusianEngine* e, int channel_id, int target, int param);
/* Channel Misc tab (sampler and synth channels; one API for both kinds).
   Levels: 0 pan offset -1..1 (0), 1 volume factor 0..2 (1), 2 Mod X offset
   -1..1 (0), 3 Mod Y offset -1..1 (0) - added to the channel's pan / volume
   (x) / INS Mod X / Mod Y; automation kinds 10..13. Time: 4 gate 0..1 (0 =
   off, else note length capped to gate x 1 step), 5 shift 0..1 (0; onset
   delay in steps), 6 swing 0..1 (0; steps only, max(pattern, channel)).
   Arpeggiator: 7 direction 0 off, 1 up, 2 down, 3 up-down, 4 down-up, 5
   random (0), 8 speed in steps 0.25 (1/64) .. 16 (1 bar) (1), 9 gate 0..1 of
   the speed (1), 10 range octaves 1..4 (1), 11 chord 0 none, 1 major, 2
   minor, 3 sus4, 4 7, 5 m7, 6 maj7, 7 dim, 8 aug (0), 12 repeat 1..8 (1).
   Echo / fat: 13 echoes 0..10 (0), 14 time in steps 0..16 (3; 0 = fat mode:
   stacked copies), 15 feedback 0..1 (0.5; velocity x fb^k), 16 pan -1..1 (0),
   17 ping-pong 0/1 (0), 18 Mod X variation -1..1 (0), 19 pitch semitones per
   echo -12..12 (0). Tracking -1..1: 20..23 key -> volume, pan, Mod X, Mod Y
   (0; relative to C5 = 72, +-1 over +-4 octaves), 24..27 velocity -> volume
   (1), pan, Mod X, Mod Y (0). Mod X / Mod Y params (2, 3, 18, 22, 23, 26, 27)
   work on every channel but the synth (synth channels: -2, get NaN). Whole values for integer
   and boolean params. Returns 0 ok, -1 unknown channel, -2 bad param, -3
   value out of range (nothing changed). */
MUSIAN_API int musian_channel_misc_param(MusianEngine* e, int channel_id, int param, float value);
/* Current value (levels: the live automated value while automation targets
   it); NaN for an unknown channel or param. */
MUSIAN_API float musian_channel_misc_get(MusianEngine* e, int channel_id, int param);
/* Arp/echo events dropped because the channel's NoteFx ring (1024 pending
   events) or held set (32 notes) was full (since the channel's NoteFx last
   became active); -2 the channel's NoteFx is not running because all 64
   NoteFx slots are in use (it plays dry); -1 unknown channel. Pending echoes
   and arp notes are cleared by stop and seek; pattern / song loop wraps keep
   them sounding. */
MUSIAN_API int musian_channel_notefx_dropped(MusianEngine* e, int channel_id);
/* 0 <= step < pattern length; step = 1/16 note. */
MUSIAN_API int musian_set_step(MusianEngine* e, int channel_id, int step, int on);
/* 1..512 steps (default 16). Steps beyond the length are kept. */
MUSIAN_API int musian_set_pattern_length(MusianEngine* e, int steps);
/* Patterns. Pattern 1 (id 1) exists from the start and is current; ids are
   stable and never reused. Channels are shared; each pattern holds its own
   length (default 16) and per-channel steps/notes. musian_set_step,
   musian_set_pattern_length and musian_set_channel_notes act on the current
   pattern. */
/* New empty pattern id (> 0), or -1 when 999 exist. */
MUSIAN_API int musian_pattern_create(MusianEngine* e);
/* 0 ok; -1 unknown id or the only pattern. Removes every clip of the pattern;
   deleting the current one makes the lowest remaining id current. */
MUSIAN_API int musian_pattern_delete(MusianEngine* e, int pattern_id);
/* Current pattern (PAT mode loops it; switches at the next block). 0 / -1 unknown. */
MUSIAN_API int musian_pattern_select(MusianEngine* e, int pattern_id);
/* 1..512 steps. 0 ok, -1 invalid steps or unknown pattern. */
MUSIAN_API int musian_pattern_set_length(MusianEngine* e, int pattern_id, int steps);
/* Like musian_set_step / musian_set_channel_notes on an explicit pattern
   (-1 unknown pattern or invalid argument, -100 unknown channel). */
MUSIAN_API int musian_set_step_in(MusianEngine* e, int pattern_id, int channel_id, int step, int on);
MUSIAN_API int musian_set_channel_notes_in(MusianEngine* e, int pattern_id, int channel_id,
                                           const int32_t* start_ticks, const int32_t* length_ticks,
                                           const uint8_t* pitches, const float* velocities,
                                           const uint8_t* muted, int count);
/* Pattern clip on a Playlist track, played in SONG mode. All values are
   timeline frames: the clip covers [start, start + length); offset is the
   pattern-local frame at the clip start (0 = pattern start). The pattern loops
   inside the clip; notes still sounding at the clip end are released there
   (10 ms); sampler step one-shots ring on. Clip id (> 0, shared id space with
   audio clips), -1 invalid (start < 0, length < 1, offset < 0, unknown
   pattern), -100 unknown track. move/remove/mute/duplicate/clip_length and
   musian_set_clip_region (any offset >= 0, length >= 1) work on it;
   musian_clip_region reports buffer_frames 0. */
MUSIAN_API int musian_add_pattern_clip(MusianEngine* e, int track_id, int pattern_id, int64_t start_frame,
                                       int64_t length_frames, int64_t offset_frames);
/* Automation clips (SONG only). Target kinds (value v is 0..1):
   0 channel volume (a = channel id; v * 1.25), 1 channel pan (a; v * 2 - 1),
   2 channel pitch (a; (v * 2 - 1) * 200 cents), 3 insert volume (a = insert
   0..64, 0 = Master insert; v * 1.25), 4 insert pan (a; v * 2 - 1), 5 effect
   param (a = insert, b = slot 0..9, c = param; v), 6 synth param (a = synth
   channel id, b = param; v), 7 master volume (v), 8 sampler channel INS Mod X
   (a; v = cutoff 0..1), 9 sampler channel INS Mod Y (a; v = resonance 0..1),
   10 channel Misc level pan (a; v * 2 - 1), 11 channel Misc level volume (a;
   v * 2), 12 / 13 sampler channel Misc level Mod X / Mod Y (a; v * 2 - 1), 14 project tempo
   (no target written: the app turns its points into musian_set_tempo_map),
   15 mixer send level (a = source insert, b = destination insert, 1..64; v *
   1.25; accepted without a link, and without effect until there is an audio
   one: a sidechain link has no level), 20 instrument param (a = instrument
   channel id other than a synth, b = param; v). Kinds 8 / 9 also take
   Tri Osc channels, 12 / 13 every instrument but the synth. Unused b/c must be 0 for
   musian_automation_value lookups to match. Returns id > 0 or -1 (bad target:
   unknown channel, empty slot, not a synth, bad index). */
MUSIAN_API int musian_automation_create(MusianEngine* e, int kind, int a, int b, int c);
/* Replaces the curve: points at clip-local ticks (PPQ 96, >= 0), value 0..1,
   tension -1..1 and curve type 0 Single, 1 Double, 2 Hold, 3 Stairs, 4 Smooth
   stairs, 5 Pulse, 6 Wave, 7 Half sine (type/tension of a point shape the
   segment that starts at it; either array may be null = 0). Points are sorted
   by time (stable: coincident points keep their order, the later one wins at
   and after its time). count 0..65536. 0 ok, -1 bad args / unknown id. */
MUSIAN_API int musian_automation_set_points(MusianEngine* e, int id, const float* ticks, const float* values,
                                            const float* tensions, const int* types, int count);
/* Deletes the automation and all its clips. 0 ok, -1 unknown. */
MUSIAN_API int musian_automation_delete(MusianEngine* e, int id);
/* Automation clip on a track (timeline frames; offset = curve-local frame at
   the clip start). Clip id (shared id space), -1 invalid/unknown automation,
   -100 unknown track. move/remove/mute/duplicate/set_clip_region apply. While
   SONG plays the value is applied every 64 timeline frames (at multiples of
   64 and at the loop start/end); seeking applies at once: where the song goes
   on at a place it did not play up to (a seek, the loop's wrap, SONG after PAT)
   every automated target returns to its knob, or to the value that its last
   clip before that place ended on, as in an export; so do all of them to their
   knobs when SONG is left for PAT. After Stop this waits for the next play,
   seek or key, so what rings out stays as it was. Automation edited while
   stopped counts as such a place at the next play. On overlapping
   clips for one target the first track wins. Where a clip ends the target
   gets the curve's exact value there and keeps it, unless another clip of the
   target plays on or starts on that frame; a jump placed on the end itself
   does not count. */
MUSIAN_API int musian_add_automation_clip(MusianEngine* e, int track_id, int automation_id, int64_t start_frame,
                                          int64_t length_frames, int64_t offset_frames);
/* Pure curve of one segment at x 0..1 (for drawing); result clamped 0..1. */
MUSIAN_API float musian_automation_eval(int type, float tension, float v0, float v1, float x);
/* Last value 0..1 applied to the target; -1 if none has been at the place the
   song is at (before its first clip, never automated, in PAT): the knob counts. */
MUSIAN_API float musian_automation_value(MusianEngine* e, int kind, int a, int b, int c);
/* 0..1: every second step is delayed by swing * half a step. */
MUSIAN_API int musian_set_swing(MusianEngine* e, float swing);
/* 0 = PAT (default: transport loops the pattern), 1 = SONG (timeline). */
MUSIAN_API int musian_set_song_mode(MusianEngine* e, int song);
/* Plays the channel's sample once, now (transport state irrelevant). */
MUSIAN_API int musian_preview_channel(MusianEngine* e, int channel_id);
/* Piano roll. Replaces the channel's notes: ticks at PPQ 96 (1 step = 24),
   start >= 0, length >= 1, pitch 0..127 (72 = C5 = sample unpitched),
   velocity 0..1, muted 0/1 (array may be NULL). count 0..4096. -1 and nothing
   changed on any invalid value; -100 unknown channel. Notes starting at or
   beyond the pattern length are kept but not played; swing does not apply.
   The playable (time-stretched) sample is the one pitched. */
MUSIAN_API int musian_set_channel_notes(MusianEngine* e, int channel_id, const int32_t* start_ticks,
                                        const int32_t* length_ticks, const uint8_t* pitches,
                                        const float* velocities, const uint8_t* muted, int count);
/* Piano-roll note with per-note properties (FL, plan 20). Set `size` to
   sizeof(MusianNoteEx) (48) and `version` to MUSIAN_NOTE_EX_VERSION (1) in
   every element; any other value is rejected (-1). Layout (bytes):
   0 size, 4 version, 8 start_ticks, 12 length_ticks, 16 velocity 0..1,
   20 pan -1..1 (added to the channel pan, clamped), 24 release 0..1 (volume
   envelope release x 4^(2r-1): 0 = x0.25, 0.5 = x1, 1 = x4; sampler: only
   with the INS volume envelope on, synth: amp release), 28 mod_x -1..1
   (added to Mod X; synth: filter cutoff), 32 mod_y -1..1 (added to Mod Y;
   synth: resonance), 36 fine_pitch -1..1 (= -100..+100 cents), 40 pitch
   0..127, 41 muted 0/1, 42 slide 0/1, 43 porta 0/1, 44 color 0..15,
   45..47 reserved (0). Defaults (velocity aside): pan 0, release 0.5, mod 0,
   fine 0, slide/porta 0, color 0 = the old API's notes, bit for bit.
   Slide notes start no voice: the sounding voices of the same channel and
   color glide (linearly in semitones) to the slide pitch over the slide
   note's length, then stay (no sounding voice: silent); never arpeggiated or
   echoed. Porta notes start at the previous note-on pitch of the same channel
   and color (none since play/seek: no glide) and glide to their own over the
   channel's slide time (sampler param 13; 0 = 50 ms; synth: its glide time,
   0 = 50 ms). Slide wins when both are set. */
#define MUSIAN_NOTE_EX_VERSION 1u
typedef struct MusianNoteEx {
  uint32_t size;
  uint32_t version;
  int32_t start_ticks;
  int32_t length_ticks;
  float velocity;
  float pan;
  float release;
  float mod_x;
  float mod_y;
  float fine_pitch;
  uint8_t pitch;
  uint8_t muted;
  uint8_t slide;
  uint8_t porta;
  uint8_t color;
  uint8_t reserved[3];
} MusianNoteEx;
/* Like musian_set_channel_notes(_in) with MusianNoteEx notes (count
   0..4096; notes may be NULL when count is 0); the _in form targets an
   explicit pattern (-1 unknown pattern). -1 and
   nothing changed on any invalid value/size/version; -100 unknown channel.
   Known limits (parked): at most 64 slide notes start on one frame
   (sampler; extras are dropped); at most 2048 steps and notes of all channels
   start on one frame (the last tracks / channels are dropped first; a layer
   counts once); porta memory holds 128 channels (on overflow one channel's
   memory is reset: its next porta note does not glide); a porta note with no previous note plays at its own pitch and
   still replaces the channel porta (plan 16) for that note, so it does not
   glide either. Porta memory is cleared on Play (from stopped), Stop, Seek
   and export; previews never feed it before Play. */
MUSIAN_API int musian_set_channel_notes_ex(MusianEngine* e, int channel_id, const MusianNoteEx* notes, int count);
MUSIAN_API int musian_set_channel_notes_ex_in(MusianEngine* e, int pattern_id, int channel_id,
                                              const MusianNoteEx* notes, int count);
/* Step with per-step properties (FL Graph Editor, plan 21). Set `size` to
   sizeof(MusianStepEx) (40) and `version` to MUSIAN_STEP_EX_VERSION (1).
   Layout (bytes): 0 size, 4 version, 8 velocity 0..1 (0.78 = the default
   step level: sampler gain velocity / 0.78, synth velocity), 12 release 0..1,
   16 fine_pitch -1..1, 20 mod_x -1..1, 24 mod_y -1..1, 28 pan -1..1 (as in
   MusianNoteEx), 32 shift 0..1 (onset delay in steps, applied after swing),
   36 pitch 0..127 (72 = C5 = the old step pitch), 37 rep 0..8 (0/1 one hit;
   N > 1: N hits at onset + floor(k x step / N), k < N, same properties, each
   one step / N long; sampler hits are cut there), 38 on 0/1, 39 reserved (0). Defaults (on aside:
   velocity 0.78, release 0.5, pitch 72, everything else 0) = the old API's
   steps, bit for bit. Hits pushed past the pattern end by swing + shift wrap
   to the start of the NEXT pass only (PAT: after the pattern wrapped since
   play/seek/export; clips: after the clip played the pattern end), never
   before the first pass. The old
   musian_set_step(_in) changes on/off only and keeps the properties.
   0 ok; -1 (nothing changed) on NULL, bad size/version/range, step outside
   the pattern length or unknown pattern; -100 unknown channel. */
#define MUSIAN_STEP_EX_VERSION 1u
typedef struct MusianStepEx {
  uint32_t size;
  uint32_t version;
  float velocity;
  float release;
  float fine_pitch;
  float mod_x;
  float mod_y;
  float pan;
  float shift;
  uint8_t pitch;
  uint8_t rep;
  uint8_t on;
  uint8_t reserved;
} MusianStepEx;
MUSIAN_API int musian_set_step_ex(MusianEngine* e, int channel_id, int step, const MusianStepEx* s);
MUSIAN_API int musian_set_step_ex_in(MusianEngine* e, int pattern_id, int channel_id, int step,
                                     const MusianStepEx* s);
/* Reads a step (any step 0..511; `out` must have size/version set). 0 ok,
   -1 bad args or unknown pattern, -100 unknown channel. */
MUSIAN_API int musian_get_step_ex_in(MusianEngine* e, int pattern_id, int channel_id, int step, MusianStepEx* out);
/* Layer channel (FL Layer): no audio and no mixer insert of its own; each
   step / note on it triggers every child channel as if played on the child
   directly (the child's own NoteFx, mono/porta, cut groups and params).
   Muting a layer drops its triggers; soloing a layer solos its children (and
   so mutes every channel that is not soloed or a child of a soloed layer).
   A child's own mute still silences it. Layers may contain layers. Returns
   the channel id (> 0) or -1. */
MUSIAN_API int musian_add_layer_channel(MusianEngine* e);
/* Replaces the layer's children (count 0..64, ids may be NULL when 0;
   duplicates collapse, order kept). 0 ok, -1 bad args or not a layer, -2 a
   cycle (the layer itself or a layer containing it), -100 unknown channel
   (layer or child). Removing a channel removes it from every layer. */
MUSIAN_API int musian_set_layer_children(MusianEngine* e, int layer_id, const int* ids, int count);
/* Writes up to `cap` child ids to `out` (may be NULL with cap 0); returns
   the child count, -1 not a layer / bad args, -100 unknown channel. */
MUSIAN_API int musian_layer_children(MusianEngine* e, int layer_id, int* out, int cap);
/* Plays the channel's sample once at `pitch`, now (one-shot, no note-off). */
MUSIAN_API int musian_preview_note(MusianEngine* e, int channel_id, int pitch, float velocity);
/* "Musian Synth" instrument channel (no sample). Returns its channel id (> 0)
   or -1. Volume/pan/mute/solo/steps/notes/routing/preview calls work on it
   unchanged: steps and musian_preview_channel play C5 (MIDI 72), velocity 0.78,
   for one step; musian_preview_note plays 0.5 s. */
MUSIAN_API int musian_add_synth_channel(MusianEngine* e);
/* Sets synth parameter `param` (0..musian_synth_param_count()-1) to a
   normalised value 0..1 (see the param table in synth/synth_params.h).
   0 ok; -1 bad args or not a synth channel; -100 unknown channel. */
MUSIAN_API int musian_synth_param(MusianEngine* e, int channel_id, int param, float value01);
MUSIAN_API int musian_synth_param_count(void);
/* Instrument channel by stable type: 1 Musian Synth (= musian_add_synth_channel),
   2 Musian Kick, 3 Tri Osc, 4 Drum Pads. Channel id (> 0) or -1 (unknown type).
   Volume/pan/mute/solo/steps/notes/routing/preview/Misc/layer calls work as on a
   synth channel, and so do the PITCH knob (sampler param 9) and every Misc param
   (Mod X / Mod Y ones too). Porta notes glide over the channel's slide time
   (sampler param 13; 0 = 50 ms). */
MUSIAN_API int musian_add_instrument_channel(MusianEngine* e, int type);
/* Type as above; 0 a sampler or layer channel, -100 unknown channel. */
MUSIAN_API int musian_instrument_type(MusianEngine* e, int channel_id);
/* Sets a parameter to a normalised value 0..1 (tables in src/instruments/
   kick.h, tri_osc.h, drum_pads.h). 0 ok; -1 bad index or value, or no
   instrument; -100 unknown channel. Automation kind 20 drives the same. */
MUSIAN_API int musian_instrument_param(MusianEngine* e, int channel_id, int param, float value01);
/* Current value (the live automated one while automation targets it); NaN
   for an unknown channel or param. */
MUSIAN_API float musian_instrument_get(MusianEngine* e, int channel_id, int param);
/* Per type: number of parameters (-1 unknown type) and default value (NaN). */
MUSIAN_API int musian_instrument_param_count(int type);
MUSIAN_API float musian_instrument_param_default(int type, int param);
/* Drum Pads: loads a sample into layer 0..3 of pad 0..15 (WAV/FLAC/MP3, decoded
   and resampled on the calling thread like musian_add_channel). The layer plays
   for note velocities vel_lo <= v < vel_hi (0..1; v = 1 too when vel_hi is 1);
   several matching layers sound together. The pad plays its layers only while
   its source parameter is "samples". path NULL changes the range of a loaded
   layer. A pad sounding the replaced sample fades it out over 5 ms.
   0 ok; -1 not found, -2 unsupported, -3 corrupt/too long; -4 bad arguments,
   not a Drum Pads channel, or NULL path on an empty layer; -100 unknown channel
   (also when it was removed during the load). Nothing changes on failure. */
MUSIAN_API int musian_pad_set_layer(MusianEngine* e, int channel_id, int pad, int layer, const char* path,
                                    float vel_lo, float vel_hi);
/* 0 ok (an empty layer too), -1 bad arguments or not Drum Pads, -100 unknown channel. */
MUSIAN_API int musian_pad_clear_layer(MusianEngine* e, int channel_id, int pad, int layer);
/* Mixer insert of one pad; -1 (default) follows the channel's. Codes as above. */
MUSIAN_API int musian_pad_set_insert(MusianEngine* e, int channel_id, int pad, int insert);
/* Hits one pad now, whatever its note. Codes as above. */
MUSIAN_API int musian_preview_pad(MusianEngine* e, int channel_id, int pad, float velocity);
/* Time-stretch samples to the project BPM, pitch preserved (default 1 = on). */
MUSIAN_API int musian_set_stretch_enabled(MusianEngine* e, int on);
/* Original BPM of a clip (is_channel 0) or channel (1): 0 = unknown (never
   stretched), else 20..999. -1 invalid, -100 unknown id. Stretching runs on a
   worker; the old buffer plays until it is ready. Clip offset/length are frames
   of the playable (stretched) buffer and are rescaled when it is swapped. */
MUSIAN_API int musian_set_original_bpm(MusianEngine* e, int clip_or_channel_id, int is_channel, double bpm);
/* Current region and playable-buffer length (frames); 0 ok, -1 unknown clip. */
MUSIAN_API int musian_clip_region(MusianEngine* e, int clip_id, int64_t* offset, int64_t* length, int64_t* buffer_frames);
/* Increments whenever a clip's playable buffer was swapped (a finished
   stretch, a cached one, or back to the original at ratio 1) or a stretch
   finished: poll, then re-read musian_clip_region. */
MUSIAN_API int64_t musian_stretch_generation(MusianEngine* e);
/* Peak since last read; resets to 0. */
MUSIAN_API void musian_master_peak(MusianEngine* e, float* l, float* r);
/* Inserts of the mixer, Master included (65): valid insert indices are
   0..count-1. */
MUSIAN_API int musian_insert_count(void);
/* Mixer (FL-style): insert 0 = Master, 1..64 = Insert 1..64. 0 ok, -1 invalid
   argument (insert out of range, value out of range). Channels and tracks
   route to Master by default. volume 0..1.25 (linear), pan -1..1, stereo_sep
   -1 (mono)..0..+1 (wider, mid/side). Parameters ramp over 10 ms. */
MUSIAN_API int musian_set_insert_volume(MusianEngine* e, int insert, float v);
MUSIAN_API int musian_set_insert_pan(MusianEngine* e, int insert, float p);
MUSIAN_API int musian_set_insert_mute(MusianEngine* e, int insert, int m);
MUSIAN_API int musian_set_insert_solo(MusianEngine* e, int insert, int s);
MUSIAN_API int musian_set_insert_stereo_sep(MusianEngine* e, int insert, float sep);
MUSIAN_API int musian_set_insert_phase_invert(MusianEngine* e, int insert, int on);
MUSIAN_API int musian_set_insert_swap(MusianEngine* e, int insert, int on);
/* band 0 low shelf, 1 peak (Q 0.7), 2 high shelf; freq 20..20000 Hz, gain
   -18..18 dB (0 = band bypassed). Shelf freq is where the full gain is reached. */
MUSIAN_API int musian_set_insert_eq(MusianEngine* e, int insert, int band, float freq_hz, float gain_db);
/* Width of an EQ band, Q 0.3 (wide) .. 8 (narrow). Defaults (the sound without
   this call): band 0 and 2 0.70710678, band 1 0.7; a value within 0.0005 of
   the default is the default. Shelves stay shelves: Q sets how steep the
   corner is, and above 0.71 it overshoots there. Kept while the gain is 0. */
MUSIAN_API int musian_set_eq_q(MusianEngine* e, int insert, int band, float q);
/* Track delay, 0 (default) .. 500 ms in whole samples: after fader and pan,
   before the mute, the sends (pre-fader ones too) and Master. A change
   crossfades over 10 ms. An export waits for the delayed sound. */
MUSIAN_API int musian_set_insert_delay(MusianEngine* e, int insert, float ms);
/* -1 invalid insert; negative (-100) unknown channel/track. */
MUSIAN_API int musian_route_channel(MusianEngine* e, int channel_id, int insert);
MUSIAN_API int musian_route_track(MusianEngine* e, int track_id, int insert);
/* Writes musian_insert_count()*2 floats (L,R per insert; Master after master volume): peak since
   the last call, then resets. -1 on null. */
MUSIAN_API int musian_mixer_peaks(MusianEngine* e, float* out);
/* Mixer effect slots: 10 per insert (slot 0..9, top to bottom), after the
   insert EQ and before fader/pan. type 0 none, 1 filter, 2 delay, 3 reverb,
   4 compressor, 5 limiter, 6 distortion, 7 parametric EQ, 8 multiband
   compressor, 9 gate, 10 transient shaper, 11 chorus, 12 flanger, 13 phaser,
   14 saturation, 15 bitcrusher, 16 utility, 17 visualizer (set replaces; 0 removes; a new
   effect starts with default parameters). Parameters, mix are 0..1
   (normalised). Disabled slot / slots switch off = bit-exact bypass; changes
   ramp 10 ms. All return 0 ok, -1 bad args (or empty slot for param). */
MUSIAN_API int musian_fx_set(MusianEngine* e, int insert, int slot, int type);
MUSIAN_API int musian_fx_param(MusianEngine* e, int insert, int slot, int param, float value01);
MUSIAN_API int musian_fx_mix(MusianEngine* e, int insert, int slot, float mix);
MUSIAN_API int musian_fx_enable(MusianEngine* e, int insert, int slot, int on);
MUSIAN_API int musian_fx_slots_enable(MusianEngine* e, int insert, int on);
/* Moves the effect at `from` to `to`; the slots in between shift by one. */
MUSIAN_API int musian_fx_move(MusianEngine* e, int insert, int from, int to);
/* Mixer routing. Send from insert src (1..64) to dst (1..64, src != dst),
   post-fader/pan (see musian_set_send_pre), level 0..1.25 (1 = 0 dB); level < 0 removes the link.
   sidechain != 0 makes it a sidechain link: no audio reaches dst, the source's
   post-fader signal fills dst's sidechain buffer (Compressor and
   Gate param 5 "Sidechain" detect on it). Level/link changes ramp 10 ms. -1 on bad args or
   if the link would create a cycle (sends and sidechain links together). */
MUSIAN_API int musian_mixer_send(MusianEngine* e, int src, int dst, float level, int sidechain);
/* pre != 0: an existing link (send or sidechain) taps src before its fader and
   pan (after EQ, effects, separation, phase and swap); mute still silences it
   and a solo elsewhere still silences a pre-fader audio send. Kept until the
   link is removed; a new link is post-fader. -1 on bad args or no link. */
MUSIAN_API int musian_set_send_pre(MusianEngine* e, int src, int dst, int pre);
/* Insert 1..64 -> Master link on/off (default on). -1 on bad args. */
MUSIAN_API int musian_mixer_to_master(MusianEngine* e, int insert, int on);
/* Visualizers. A watched point keeps the last 2 s of its signal; where nobody
   watches nothing is done. slot -1 = what the insert puts out, where its peak
   meter is (after fader, pan, delay and mute; insert 0 = Master after the
   master volume). slot 0..9 = the input of the visualizer effect (type 17)
   there: it goes with the effect in musian_fx_move and ends when the effect is
   replaced or removed. All these calls return -1 when the point is not
   watched (any more): watch it again. Watchers are counted: one off per on.
   0 ok, -1 bad args / no visualizer there / not watched, -2 too many points
   (4 inserts, 8 effects). Nothing here changes the sound or an export; while
   one runs the points rest. */
MUSIAN_API int musian_scope_watch(MusianEngine* e, int insert, int slot, int on);
/* Up to `frames` stereo frames (interleaved) from *pos on; *pos becomes the
   position after them: pass it again for the next ones. *pos -1 = the newest
   `frames`. A reader more than 2 s late skips ahead (*pos - returned is where
   the block starts). Returns the frames read, 0 = nothing new. */
MUSIAN_API int musian_scope_read(MusianEngine* e, int insert, int slot, int64_t* pos, float* lr, int frames);
/* Spectrum of the newest fft_size (2048, 4096, 8192) frames, Hann window, on
   `bins` (2..4096) log-spaced points: bin b is at 20 * 1000^(b / (bins - 1))
   Hz. dBFS of the louder side: a sine of peak x dBFS reads x; -144 = silence.
   2048 frames of a 96 kHz engine are too short for the lowest notes: 20-30 Hz
   reads up to 4 dB off there (use 4096 or more).
   Returns bins; 0 = at rest (no new sound for 250 ms: device stopped, effect
   bypassed, export), db is all -144. */
MUSIAN_API int musian_scope_spectrum(MusianEngine* e, int insert, int slot, float* db, int bins, int fft_size);
/* ITU-R BS.1770-4 / EBU R 128. -144 = silence. */
typedef struct MusianLoudness {
  float momentary;  /* LUFS, last 400 ms */
  float short_term; /* LUFS, last 3 s (or what there is so far) */
  float integrated; /* LUFS since the watch or the last reset, gated */
  float true_peak;  /* dBTP (4x), highest since the watch or the last reset */
  float peak_l;     /* dBFS, highest sample of the last 400 ms */
  float peak_r;
  float rms_l;      /* dBFS, last 400 ms (a full-scale sine reads -3) */
  float rms_r;
} MusianLoudness;
/* Measures what came since the last call: call it at least every 2 s, later
   ones leave a hole in the integrated value. Returns 1; 0 = at rest (all but
   integrated and true_peak read -144). */
MUSIAN_API int musian_loudness(MusianEngine* e, int insert, int slot, MusianLoudness* out);
/* Starts integrated and true peak over; the other values go on. */
MUSIAN_API int musian_loudness_reset(MusianEngine* e, int insert, int slot);
/* Cost of rendering as a share of the time the sound lasts (1 = all of it),
   over the last half second; 0 at rest. */
typedef struct MusianCpuLoad {
  float average;
  float peak;          /* worst block of the last second */
  int64_t late_blocks; /* blocks that took longer than they last, since the engine was made */
} MusianCpuLoad;
MUSIAN_API int musian_cpu_load(MusianEngine* e, MusianCpuLoad* out); /* 0 / -1 null */
/* Measures each channel, insert and effect while on (off by default: it costs
   a little). 0 / -1 null engine. */
MUSIAN_API int musian_cpu_detail(MusianEngine* e, int on);
typedef struct MusianLoadItem {
  int32_t kind; /* 0 channel, 1 insert (its effects included), 2 effect */
  int32_t id;   /* channel id, or insert 0..64 */
  int32_t slot; /* effect: slot 0..9, else -1 */
  float load;   /* as in MusianCpuLoad.average */
} MusianLoadItem;
/* The costliest items first, those that cost nothing left out. Returns the
   items written (<= cap); 0 at rest, with the detail off, or in the first half
   second; -1 bad args. What is missing from the average (audio clips, inputs)
   is in no item. */
MUSIAN_API int musian_cpu_items(MusianEngine* e, MusianLoadItem* out, int cap);
/* Parameter count for a type (0 for none), -1 for an unknown type. */
MUSIAN_API int musian_fx_param_count(int type);
/* Processes as the device callback would (for tests/export). While a device is
   running this writes zeros and does nothing else (single audio consumer). */
MUSIAN_API void musian_render_offline(MusianEngine* e, float* out_interleaved, int frames);

/* Export (Ctrl+R) to WAV on an engine-owned worker thread. format 0 = 16-bit
   PCM (TPDF dither), 1 = 24-bit PCM (TPDF dither), 2 = 32-bit float; channels
   1 (mono, (L+R)/2) or 2; range 0 = song (0 .. end of the last clip, SONG
   mode), 1 = current pattern (one pass, PAT mode); tail 0 = let the sound
   ring out (until Master stays under -90 dBFS for 200 ms with no audible Delay
   or channel echo due, note still in its attack or sample playing, at most 10 s past the range end), 1 = cut at the range end. split != 0 writes
   <stem>_Master.wav plus <stem>_<insert name>.wav for each insert 1..64 that
   produced a non-silent post-fader sample (same length as Master; names
   sanitised, default "Insert N"); otherwise one file at path. Files are
   written as <file>.tmp and renamed when complete. While exporting the live
   output is silent and the transport is taken over; position, play state,
   PAT/SONG mode and loop are restored afterwards (voices and effect tails
   are cleared, live automated values return). Pending time
   stretches of the exported range are waited for first (running, progress 0,
   live output still on; cancel works). Clips, channels, tracks and commands
   edited after that do not reach the file; mixer values, effects and the BPM of
   synced Delays do: leave them alone while it runs. The result only depends on the
   project, never on what was played before: it starts from the knob values
   (settled: no ramp from another value at the first frames) with every LFO and
   effect starting over. The metronome is never rendered.
   Returns 0 started, -1 bad args, -2 an export is running, -3 I/O (folder
   missing / path is a folder). Errors opening or writing files later end in
   state 4 with every partial file deleted. */
MUSIAN_API int musian_export_start(MusianEngine* e, const char* path_utf8, int format, int channels,
                                   int range, int tail, int split);
/* 0..1 (1 only once done). */
MUSIAN_API float musian_export_progress(MusianEngine* e);
/* 0 idle, 1 running, 2 done, 3 cancelled, 4 error. */
MUSIAN_API int musian_export_state(MusianEngine* e);
/* Stops a running export within one block, deletes its partial files and
   waits for the worker (state 3). 0 cancelled, -1 nothing running. */
MUSIAN_API int musian_export_cancel(MusianEngine* e);
/* Newline-separated UTF-8 paths written by the last finished export (Master
   first). Copies at most buf_len-1 bytes plus a NUL (buf may be null when
   buf_len is 0); returns the full length in bytes without the NUL, -1 on a
   null engine. */
MUSIAN_API int musian_export_files(MusianEngine* e, char* buf, int buf_len);
/* Insert 1..64 display name used for split file names. -1 on bad args. */
MUSIAN_API int musian_export_set_insert_name(MusianEngine* e, int insert, const char* name_utf8);

/* Audio input and recording. Inserts 1..64 (Master, 0, never takes an input).
   musian_input_device_count re-reads the WASAPI capture endpoints (-1 null
   engine); musian_input_device_info indexes that list: UTF-8 id and friendly
   name copied with truncation + NUL, channels, isDefault (1 = Windows default).
   0 ok, -1 bad index. */
MUSIAN_API int musian_input_device_count(MusianEngine* e);
MUSIAN_API int musian_input_device_info(MusianEngine* e, int index, char* id_buf, int id_len, char* name_buf,
                                        int name_len, int* channels, int* is_default);
/* device_id null = no input. mode 0 channel 1, 1 channel 2, 2 stereo (mono
   device: channel 1). 0 ok, -1 bad insert (incl. 0) or mode (channel 2 on a
   mono device), -2 device missing, -3 access denied (Windows microphone
   privacy), -4 other failure. */
MUSIAN_API int musian_insert_set_input(MusianEngine* e, int insert, const char* device_id_utf8, int mode);
/* The input is heard through the insert (pre-fx) while armed and monitor is
   on (default on); armed inserts with an input record. 0 ok, -1 bad insert. */
MUSIAN_API int musian_insert_arm(MusianEngine* e, int insert, int armed);
MUSIAN_API int musian_insert_monitor(MusianEngine* e, int insert, int on);
/* Record mode. With it on, the next musian_play records every armed insert
   with an input (count_in: one bar of click first, in the time signature and
   tempo at the start position, transport held, then recording starts there). Stop, record off, or a lost
   input device ends the pass. */
MUSIAN_API int musian_record_set(MusianEngine* e, int on, int count_in);
/* 0 idle, 1 count-in, 2 recording, 3 finished (takes ready), 4 error. */
MUSIAN_API int musian_record_state(MusianEngine* e);
/* Finished takes not read yet (queued across passes), one per line:
   insert|path_utf8|start_frame|offset_frames|channels. start_frame = timeline
   frame where recording started; offset_frames = input + output latency +
   frames waiting in the input ring + compensation (clamped >= 0): place the
   clip at start_frame with that offset into the file. Same buffer contract as
   musian_export_files; a call whose buffer holds the whole list also clears
   the queue (read-and-clear), a size query (null / 0) only peeks. */
MUSIAN_API int musian_record_takes(MusianEngine* e, char* buf, int buf_len);
/* Frames lost in the current/last pass (ring overflow). */
/* Drops the queued takes and those of the live pass (when it ends); the
   files stay on disk. For New/Open during a pass. 0 / -1 null engine. */
MUSIAN_API int musian_record_discard(MusianEngine* e);
MUSIAN_API int64_t musian_record_dropped(MusianEngine* e);
/* Manual latency compensation, -200..200 ms (default 0). -1 out of range. */
MUSIAN_API int musian_set_latency_comp_ms(MusianEngine* e, int ms);
/* Folder for <Insert name>_<n>.wav (created if needed); null/empty =
   Documents\Musian\Gravações. Applies from the next Play. When it cannot be
   used as the pass begins (gone, not writable, little room), the takes go to
   Documents\Musian\Gravações: see musian_record_trouble. */
MUSIAN_API int musian_record_set_folder(MusianEngine* e, const char* folder_utf8);
/* Can takes go to that folder now? 0 yes, 1 it is gone or not writable, 2
   little room, -1 null engine. May wait for a drive: not on the UI thread. */
MUSIAN_API int musian_record_check_folder(MusianEngine* e);
/* Bits about the current or last pass, set as soon as they are so: 1 it records
   in the default folder, 2 a file failed (what it held is kept if possible). */
MUSIAN_API int musian_record_trouble(MusianEngine* e);
/* The same of the pass before that one, and 4: it lost audio. A pass that
   begins while the last one is still being written takes the place of its
   state, trouble and dropped frames. */
MUSIAN_API int musian_record_trouble_before(MusianEngine* e);

/* On: a record pass also runs with no armed input (count-in, states 1..3, no
   take), for recording notes and automation. Applies from the next play. */
MUSIAN_API int musian_record_set_notes(MusianEngine* e, int on);
/* Off: a record pass takes no audio, whatever is armed (default on). */
MUSIAN_API int musian_record_set_audio(MusianEngine* e, int on);

/* Live playing (plan 30). A note sounds from note_on until note_off, through
   loops and seeks. musian_stop, an export, or removing its channel ends it.
   Kick and Drum Pads are one-shots and ring on. A layer plays its children.
   The channel's Misc settings apply as to a sequenced note: gate and time shift,
   the arpeggiator (over the keys held) and the echoes, which last as long as the note
   did. Without a free NoteFx slot the channel plays dry, as sequenced. Never
   in an export: input during one is ignored.
   With a device the events keep their distance to each other and sound one
   buffer after they happened; offline they happen at the next frame rendered.
   note_on: 0, -1 bad argument, -100 unknown channel, -2 queue full. A key on
   twice is hit again. note_off of a key that is not on does nothing. */
MUSIAN_API int musian_live_note_on(MusianEngine* e, int channel_id, int pitch, float velocity);
MUSIAN_API int musian_live_note_off(MusianEngine* e, int channel_id, int pitch);
/* Ends every live note of the app and of every device; pedals up, wheels centred. */
MUSIAN_API int musian_live_panic(MusianEngine* e);

/* MIDI input. count reads the devices again (-1 null engine), closing those
   unplugged; info indexes that list: UTF-8 id (stable across runs) and name,
   *handle = the open input or 0. Buffers as musian_input_device_info. */
MUSIAN_API int musian_midi_in_count(MusianEngine* e);
/* The same on a thread of the engine, for a scan every now and then: returns at
   once with the number of scans finished so far (it changes when the list is
   new). musian_midi_in_listed is the size of the last list, without reading. */
MUSIAN_API int musian_midi_in_rescan(MusianEngine* e);
MUSIAN_API int musian_midi_in_listed(MusianEngine* e);
MUSIAN_API int musian_midi_in_info(MusianEngine* e, int index, char* id_buf, int id_len, char* name_buf, int name_len,
                                   int* handle);
/* Handle > 0 (the same when already open; up to 8 at once), -1 bad argument,
   -2 missing, -3 in use by another program, -4 other failure, -5 too many. */
MUSIAN_API int musian_midi_in_open(MusianEngine* e, const char* id_utf8);
/* Its notes end. 0 / -1 unknown handle. */
MUSIAN_API int musian_midi_in_close(MusianEngine* e, int handle);
/* 1 open, 0 closed or unplugged (its notes ended; open it again when it is
   back in the list, which gives a new handle). */
MUSIAN_API int musian_midi_in_state(MusianEngine* e, int handle);
/* velocity_curve 0 soft (v^0.6), 1 linear (default), 2 hard (v^1.7);
   bend_semitones 0..24 (default 2). 0 / -1. */
MUSIAN_API int musian_midi_in_config(MusianEngine* e, int handle, int velocity_curve, float bend_semitones);
/* Channel that the devices play (0 = none, the default: events are only
   reported). Notes held stay on the channel they started on. The wheel bends the
   whole channel its device plays, until centred. 0, -1, -100 unknown channel. */
MUSIAN_API int musian_midi_set_target(MusianEngine* e, int channel_id);

#define MUSIAN_MIDI_NOTE_ON 1
#define MUSIAN_MIDI_NOTE_OFF 2
#define MUSIAN_MIDI_CONTROLLER 3
#define MUSIAN_MIDI_PITCH_BEND 4
#define MUSIAN_MIDI_PRESSURE 5
/* Events before this one were lost (not polled for too long): forget every
   open note. Only type and clock are set. */
#define MUSIAN_MIDI_LOST 6
/* Only with musian_record_set_notes: the song starts, stops, wraps, jumps or
   changes pattern at `clock`; state, frame, tick, pass and pattern tell where
   it goes on from (as rendered: latency not taken out). */
#define MUSIAN_MIDI_TRANSPORT 7
/* What was played, live_note_on/off included, stamped with the song position
   heard at that moment (output latency taken out). */
typedef struct MusianMidiEvent {
  int64_t frame;        /* song frame; pattern frame when pattern > 0 */
  double tick;          /* the same in ticks (96 per quarter), tempo map applied */
  int64_t clock;        /* engine frames when it was played, never goes back: lengths, and time
                           while stopped. MUSIAN_MIDI_TRANSPORT: when it is rendered */
  int32_t type;         /* MUSIAN_MIDI_* */
  int32_t device;       /* handle, 0 = the app */
  int32_t midi_channel; /* 0..15 */
  int32_t data;         /* pitch, or controller number */
  float value;          /* velocity (curve applied), controller, pressure 0..1; bend -1..1 */
  int32_t channel;      /* rack channel played, 0 none */
  int32_t state;        /* 0 stopped, 1 playing, 2 before the start: count-in, or just
                           before play. frame and tick count back from it, below 0 too */
  int32_t pass;         /* changes when the playhead jumps: play, loop wrap, seek */
  int32_t pattern;      /* PAT mode: the pattern playing; 0 = SONG */
  int32_t forced;       /* note off that no key sent: stop, panic, unplugged, export, removed channel */
  int32_t note;         /* the same number on a note's on and off */
  int32_t reserved;
} MusianMidiEvent;
/* Reads up to cap events, oldest first; returns how many, -1 bad argument.
   Every note-on is followed by one note-off, sent when the note ends: with the
   pedal (CC 64) down, when the pedal comes up. Events flow while the engine renders. */
MUSIAN_API int musian_midi_poll(MusianEngine* e, MusianMidiEvent* out, int cap);
/* Messages lost so far because a queue was full. */
MUSIAN_API int64_t musian_midi_dropped(MusianEngine* e);

/* Audio editor (plan 15). A handle holds one decoded file at its own rate and
   channel count (1 or 2), on the control thread. Unknown handle: -1. */
/* handle > 0, -1 unreadable/unsupported, -2 longer than 30 minutes. */
MUSIAN_API int musian_edit_open(MusianEngine* e, const char* path_utf8);
MUSIAN_API int musian_edit_close(MusianEngine* e, int h);
MUSIAN_API int64_t musian_edit_length(MusianEngine* e, int h);
MUSIAN_API int musian_edit_info(MusianEngine* e, int h, int* rate, int* channels);
/* Per bin, per channel interleaved min,max of [from, to) (bins * channels * 2
   floats). Bins narrower than a frame show the frame under them. bins, -1. */
MUSIAN_API int musian_edit_peaks(MusianEngine* e, int h, int64_t from, int64_t to, float* out_min_max, int bins);
/* op 0 normalize (peak -0.1 dBFS, one gain for all channels), 1 fade in,
   2 fade out (equal power), 3 reverse, 4 gain (param dB, -24..24), 5 silence,
   6 delete, 7 crop (keep [from, to)); 5-7 use 2 ms equal-power edges.
   0 ok, -1 bad range/op/param (delete of everything too), -4 out of memory
   (buffer and history unchanged). */
MUSIAN_API int musian_edit_apply(MusianEngine* e, int h, int op, int64_t from, int64_t to, float param);
/* Bounded history: 32 steps or 512 MB (the newest step always kept).
   0 / -1 nothing to undo/redo / -4 out of memory (unchanged). */
MUSIAN_API int musian_edit_undo(MusianEngine* e, int h);
MUSIAN_API int musian_edit_redo(MusianEngine* e, int h);
MUSIAN_API int musian_edit_can_undo(MusianEngine* e, int h); /* 1 / 0 / -1 */
MUSIAN_API int musian_edit_can_redo(MusianEngine* e, int h);
/* Plays a copy of [from, to) on Master at unity (resampled to the engine
   rate); stops the song transport. loop != 0 wraps. 0 / -1 bad handle/range /
   -4 out of memory. */
MUSIAN_API int musian_edit_preview(MusianEngine* e, int h, int64_t from, int64_t to, int loop);
MUSIAN_API int musian_edit_preview_stop(MusianEngine* e);
/* Buffer frame under the preview (from right after musian_edit_preview, then
   per rendered block), -1 none playing. */
MUSIAN_API int64_t musian_edit_preview_pos(MusianEngine* e);
/* Float-32 WAV at the buffer's rate/channels, written to <path>.tmp then
   renamed (atomic). 0 / -1 I/O error. */
MUSIAN_API int musian_edit_save(MusianEngine* e, int h, const char* path_utf8);

/* Audio file preview (Browser). Plays any WAV/FLAC/MP3 after Master's effects
   at Master's level; never in an export or a recording. The file is read and
   decoded progressively on a worker, so the call returns at once and long
   files start fast. A new call replaces the running preview (5 ms fade) and
   cancels one still loading. 0 ok, -1 bad arguments, -2 an
   export is running. */
MUSIAN_API int musian_preview_file(MusianEngine* e, const char* path_utf8, float gain);
MUSIAN_API int musian_preview_file_stop(MusianEngine* e);
/* Level of the running preview (0..2). */
MUSIAN_API int musian_preview_file_gain(MusianEngine* e, float gain);
/* Seconds played (0 while loading); -1 nothing playing. When the last file
   could not be played: -2 missing/unreadable, -3 unsupported, -4 corrupt. */
MUSIAN_API double musian_preview_file_pos(MusianEngine* e);
/* Reads a file without an engine (call from any thread; slow for long files):
   min,max per bin over its channels (bins * 2 floats), rate, channels and
   frames (each may be null). Long WAVs are sampled, not read whole. A nonzero
   *cancel, checked while decoding, ends it. Returns bins, -1 bad arguments,
   -2 missing/unreadable, -3 unsupported, -4 corrupt, -5 cancelled. */
MUSIAN_API int musian_file_overview(const char* path_utf8, float* out_min_max, int bins, int* rate, int* channels,
                                    int64_t* frames, const int32_t* cancel);

#ifdef __cplusplus
}
#endif

#endif /* MUSIAN_ENGINE_H */
