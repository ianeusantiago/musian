#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <limits>
#include <vector>
#include "engine.h"
#include "synth/synth_params.h"
#include "musian/musian_engine.h"
#include "fx/fx_factory.h"

struct MusianEngine {
  explicit MusianEngine(int rate) : engine(rate) {}
  musian::Engine engine;
};

static_assert(MUSIAN_OUTPUT_BAD_ARGS == musian::OutputError::kBadArgs && MUSIAN_OUTPUT_MISSING == musian::OutputError::kMissing &&
              MUSIAN_OUTPUT_IN_USE == musian::OutputError::kInUse && MUSIAN_OUTPUT_NOT_ALLOWED == musian::OutputError::kNotAllowed &&
              MUSIAN_OUTPUT_MODE == musian::OutputError::kMode && MUSIAN_OUTPUT_RATE == musian::OutputError::kRate &&
              MUSIAN_OUTPUT_RECORDING == musian::OutputError::kRecording && MUSIAN_OUTPUT_FAILED == musian::OutputError::kFailed);

namespace {
// No exception may cross the C boundary.
template <class R, class F>
R guarded(R onError, F&& f) noexcept {
  try {
    return f();
  } catch (...) {
    return onError;
  }
}
template <class F>
void guardedVoid(F&& f) noexcept {
  try {
    f();
  } catch (...) {
  }
}
}  // namespace

extern "C" {

MusianEngine* musian_create(int sample_rate) {
  if (sample_rate <= 0) return nullptr;
  try {
    return new MusianEngine(sample_rate);
  } catch (...) {
    return nullptr;
  }
}
void musian_destroy(MusianEngine* e) { guardedVoid([&] { delete e; }); }
int musian_start_device(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.startDevice() : -1; });
}
void musian_stop_device(MusianEngine* e) { guardedVoid([&] {
  guardedVoid([&] { if (e) e->engine.stopDevice(); });
}); }
int musian_device_healthy(MusianEngine* e) {
  return guarded<int>(0, [&] { return e && e->engine.deviceHealthy() ? 1 : 0; });
}
int musian_add_track(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.addTrack() : -1; });
}
int musian_load_clip(MusianEngine* e, int track_id, const char* path, int64_t start_frame) {
  if (!e || !path) return -1;
  return guarded<int>(-1, [&] { return e->engine.loadClip(track_id, path, start_frame); });
}
int musian_move_clip(MusianEngine* e, int clip_id, int track_id, int64_t start_frame) {
  return guarded<int>(-1, [&] { return e ? e->engine.moveClip(clip_id, track_id, start_frame) : -1; });
}
int musian_remove_clip(MusianEngine* e, int clip_id) {
  return guarded<int>(-1, [&] { return e ? e->engine.removeClip(clip_id) : -1; });
}
int64_t musian_clip_length(MusianEngine* e, int clip_id) {
  return guarded<int64_t>(-1, [&] { return e ? e->engine.clipLength(clip_id) : -1; });
}
int musian_clip_peaks(MusianEngine* e, int clip_id, float* out_min_max, int bins) {
  return guarded<int>(-1, [&] { return e ? e->engine.clipPeaks(clip_id, out_min_max, bins) : -1; });
}
void musian_set_track_volume(MusianEngine* e, int t, float v) {
  guardedVoid([&] { if (e) e->engine.setTrackVolume(t, v); });
}
void musian_set_track_pan(MusianEngine* e, int t, float p) {
  guardedVoid([&] { if (e) e->engine.setTrackPan(t, p); });
}
void musian_set_track_mute(MusianEngine* e, int t, int m) {
  guardedVoid([&] { if (e) e->engine.setTrackMute(t, m != 0); });
}
void musian_set_track_solo(MusianEngine* e, int t, int s) {
  guardedVoid([&] { if (e) e->engine.setTrackSolo(t, s != 0); });
}
int musian_play(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.play() : -1; });
}
void musian_stop(MusianEngine* e) {
  guardedVoid([&] { if (e) e->engine.stop(); });
}
void musian_pause(MusianEngine* e) {
  guardedVoid([&] { if (e) e->engine.pause(); });
}
int musian_set_bpm(MusianEngine* e, double bpm) {
  return guarded<int>(-1, [&] { return e ? e->engine.setBpm(bpm) : -1; });
}
int musian_seek(MusianEngine* e, int64_t frame) {
  return guarded<int>(-1, [&] { return e ? e->engine.seek(frame) : -1; });
}
int musian_set_loop(MusianEngine* e, int64_t s, int64_t e_, int enabled) {
  return guarded<int>(-1, [&] { return e ? e->engine.setLoop(s, e_, enabled != 0) : -1; });
}
int musian_set_tempo_map(MusianEngine* e, const MusianTempoPoint* points, int count) {
  return guarded<int>(-1, [&] {
    if (!e || count < 0 || count > 65536 || (count > 0 && !points)) return -1;
    std::vector<musian::TempoMap::Point> p(static_cast<size_t>(count));
    for (int i = 0; i < count; ++i) p[static_cast<size_t>(i)] = {points[i].tick, points[i].bpm, points[i].curve};
    return e->engine.setTempoMap(p.data(), count);
  });
}
int musian_set_time_signatures(MusianEngine* e, const MusianTimeSig* sigs, int count) {
  return guarded<int>(-1, [&] {
    if (!e || count < 0 || count > 65536 || (count > 0 && !sigs)) return -1;
    std::vector<musian::TimeSigMap::Sig> g(static_cast<size_t>(count));
    for (int i = 0; i < count; ++i) g[static_cast<size_t>(i)] = {sigs[i].tick, sigs[i].num, sigs[i].den};
    return e->engine.setTimeSignatures(g.data(), count);
  });
}
int musian_set_loop_region(MusianEngine* e, int64_t start_tick, int64_t end_tick) {
  return guarded<int>(-1, [&] { return e ? e->engine.setLoopRegion(start_tick, end_tick) : -1; });
}
int musian_place_clip_ticks(MusianEngine* e, int clip_id, int track_id, double start_tick, double length_ticks) {
  return guarded<int>(-1, [&] { return e ? e->engine.placeClipTicks(clip_id, track_id, start_tick, length_ticks) : -1; });
}
int musian_clip_ticks(MusianEngine* e, int clip_id, double* start_tick, double* length_ticks) {
  return guarded<int>(-1, [&] {
    return e && start_tick && length_ticks ? e->engine.clipTicks(clip_id, start_tick, length_ticks) : -1;
  });
}
int64_t musian_tick_to_frame(MusianEngine* e, double tick) {
  return guarded<int64_t>(-1, [&]() -> int64_t {
    if (!e || !std::isfinite(tick)) return -1;
    return std::llround(e->engine.tickToFrame(tick));
  });
}
double musian_frame_to_tick(MusianEngine* e, int64_t frame) {
  return guarded<double>(-1.0, [&] { return e ? e->engine.frameToTick(static_cast<double>(frame)) : -1.0; });
}
int64_t musian_bar_at_tick(MusianEngine* e, int64_t tick) {
  return guarded<int64_t>(-1, [&]() -> int64_t { return e ? e->engine.barAtTick(tick) : -1; });
}
int musian_set_metronome(MusianEngine* e, int enabled) {
  return guarded<int>(-1, [&] { if (!e) return -1; e->engine.setMetronome(enabled != 0); return 0; });
}
void musian_set_master_volume(MusianEngine* e, float v) {
  guardedVoid([&] { if (e) e->engine.setMasterVolume(v); });
}
int musian_set_clip_region(MusianEngine* e, int clip_id, int64_t offset_frames, int64_t length_frames) {
  return guarded<int>(-1, [&] { return e ? e->engine.setClipRegion(clip_id, offset_frames, length_frames) : -1; });
}
int musian_set_clip_gain(MusianEngine* e, int clip_id, float gain) {
  return guarded<int>(-1, [&] { return e ? e->engine.setClipGain(clip_id, gain) : -1; });
}
int musian_set_clip_mute(MusianEngine* e, int clip_id, int muted) {
  return guarded<int>(-1, [&] { return e ? e->engine.setClipMute(clip_id, muted != 0) : -1; });
}
int musian_duplicate_clip(MusianEngine* e, int clip_id, int track_id, int64_t start_frame) {
  return guarded<int>(-1, [&] { return e ? e->engine.duplicateClip(clip_id, track_id, start_frame) : -1; });
}
int musian_add_channel(MusianEngine* e, const char* path) {
  if (!e || !path) return -1;
  return guarded<int>(-1, [&] { return e->engine.addChannel(path); });
}
int musian_set_channel_sample(MusianEngine* e, int ch, const char* path) {
  if (!e || !path) return -1;
  return guarded<int>(-1, [&] { return e->engine.setChannelSample(ch, path); });
}
int musian_remove_channel(MusianEngine* e, int ch) {
  return guarded<int>(-1, [&] { return e ? e->engine.removeChannel(ch) : -1; });
}
int musian_set_channel_volume(MusianEngine* e, int ch, float v) {
  return guarded<int>(-1, [&] { return e ? e->engine.setChannelVolume(ch, v) : -1; });
}
int musian_set_channel_pan(MusianEngine* e, int ch, float p) {
  return guarded<int>(-1, [&] { return e ? e->engine.setChannelPan(ch, p) : -1; });
}
int musian_set_channel_mute(MusianEngine* e, int ch, int m) {
  return guarded<int>(-1, [&] { return e ? e->engine.setChannelMute(ch, m != 0) : -1; });
}
int musian_set_channel_solo(MusianEngine* e, int ch, int s) {
  return guarded<int>(-1, [&] { return e ? e->engine.setChannelSolo(ch, s != 0) : -1; });
}
int musian_channel_sampler_param(MusianEngine* e, int ch, int param, float value) {
  return guarded<int>(-1, [&] { return e ? e->engine.setSamplerParam(ch, param, value) : -1; });
}
float musian_channel_sampler_get(MusianEngine* e, int ch, int param) {
  return guarded<float>(std::numeric_limits<float>::quiet_NaN(),
                        [&] { return e ? e->engine.samplerParam(ch, param) : std::numeric_limits<float>::quiet_NaN(); });
}
int musian_channel_ins_param(MusianEngine* e, int ch, int target, int param, float value) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsParam(ch, target, param, value) : -1; });
}
float musian_channel_ins_get(MusianEngine* e, int ch, int target, int param) {
  return guarded<float>(std::numeric_limits<float>::quiet_NaN(),
                        [&] { return e ? e->engine.insParam(ch, target, param) : std::numeric_limits<float>::quiet_NaN(); });
}
int musian_channel_misc_param(MusianEngine* e, int ch, int param, float value) {
  return guarded<int>(-1, [&] { return e ? e->engine.setMiscParam(ch, param, value) : -1; });
}
float musian_channel_misc_get(MusianEngine* e, int ch, int param) {
  return guarded<float>(std::numeric_limits<float>::quiet_NaN(),
                        [&] { return e ? e->engine.miscParam(ch, param) : std::numeric_limits<float>::quiet_NaN(); });
}
int musian_channel_notefx_dropped(MusianEngine* e, int ch) {
  return guarded<int>(-1, [&] { return e ? e->engine.noteFxDropped(ch) : -1; });
}
int musian_set_step(MusianEngine* e, int ch, int step, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.setStep(ch, step, on != 0) : -1; });
}
int musian_set_pattern_length(MusianEngine* e, int steps) {
  return guarded<int>(-1, [&] { return e ? e->engine.setPatternLength(steps) : -1; });
}
int musian_pattern_create(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.createPattern() : -1; });
}
int musian_pattern_delete(MusianEngine* e, int id) {
  return guarded<int>(-1, [&] { return e ? e->engine.deletePattern(id) : -1; });
}
int musian_pattern_select(MusianEngine* e, int id) {
  return guarded<int>(-1, [&] { return e ? e->engine.selectPattern(id) : -1; });
}
int musian_pattern_set_length(MusianEngine* e, int id, int steps) {
  return guarded<int>(-1, [&] { return e ? e->engine.setPatternLengthOf(id, steps) : -1; });
}
int musian_set_step_in(MusianEngine* e, int pattern, int ch, int step, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.setStepIn(pattern, ch, step, on != 0) : -1; });
}
int musian_set_channel_notes_in(MusianEngine* e, int pattern, int ch, const int32_t* start_ticks,
                                const int32_t* length_ticks, const uint8_t* pitches,
                                const float* velocities, const uint8_t* muted, int count) {
  return guarded<int>(-1, [&] {
    return e ? e->engine.setChannelNotesIn(pattern, ch, start_ticks, length_ticks, pitches, velocities,
                                           muted, count)
             : -1;
  });
}
int musian_add_pattern_clip(MusianEngine* e, int track, int pattern, int64_t start, int64_t length,
                            int64_t offset) {
  return guarded<int>(-1, [&] { return e ? e->engine.addPatternClip(track, pattern, start, length, offset) : -1; });
}
int musian_automation_create(MusianEngine* e, int kind, int a, int b, int c) {
  return guarded<int>(-1, [&] { return e ? e->engine.automationCreate({kind, a, b, c}) : -1; });
}
int musian_automation_set_points(MusianEngine* e, int id, const float* t, const float* v, const float* tension,
                                 const int* type, int count) {
  return guarded<int>(-1, [&] { return e ? e->engine.automationSetPoints(id, t, v, tension, type, count) : -1; });
}
int musian_automation_delete(MusianEngine* e, int id) {
  return guarded<int>(-1, [&] { return e ? e->engine.automationDelete(id) : -1; });
}
int musian_add_automation_clip(MusianEngine* e, int track, int id, int64_t start, int64_t length, int64_t offset) {
  return guarded<int>(-1, [&] { return e ? e->engine.addAutomationClip(track, id, start, length, offset) : -1; });
}
float musian_automation_eval(int type, float tension, float v0, float v1, float x) {
  return musian::evalCurve(type, tension, v0, v1, x);
}
float musian_automation_value(MusianEngine* e, int kind, int a, int b, int c) {
  return guarded<float>(-1.f, [&] { return e ? e->engine.automationValue({kind, a, b, c}) : -1.f; });
}
int musian_set_swing(MusianEngine* e, float swing) {
  return guarded<int>(-1, [&] { return e ? e->engine.setSwing(swing) : -1; });
}
int musian_set_song_mode(MusianEngine* e, int song) {
  if (!e || (song != 0 && song != 1)) return -1;
  return guarded<int>(-1, [&] { return e->engine.setSongMode(song == 1); });
}
int musian_preview_channel(MusianEngine* e, int ch) {
  return guarded<int>(-1, [&] { return e ? e->engine.previewChannel(ch) : -1; });
}
int musian_set_channel_notes(MusianEngine* e, int ch, const int32_t* start_ticks,
                             const int32_t* length_ticks, const uint8_t* pitches,
                             const float* velocities, const uint8_t* muted, int count) {
  return guarded<int>(-1, [&] {
    return e ? e->engine.setChannelNotes(ch, start_ticks, length_ticks, pitches, velocities, muted, count)
             : -1;
  });
}
namespace {
static_assert(sizeof(MusianNoteEx) == 48, "MusianNoteEx layout is part of the ABI");
static_assert(offsetof(MusianNoteEx, start_ticks) == 8 && offsetof(MusianNoteEx, velocity) == 16 &&
                  offsetof(MusianNoteEx, fine_pitch) == 36 && offsetof(MusianNoteEx, pitch) == 40 &&
                  offsetof(MusianNoteEx, porta) == 43 && offsetof(MusianNoteEx, color) == 44,
              "MusianNoteEx field offsets are part of the ABI (Dart mirrors them)");
bool inRange(float v, float lo, float hi) { return v >= lo && v <= hi; }  // false for NaN
int setNotesEx(MusianEngine* e, int pattern, int ch, const MusianNoteEx* in, int count) {
  if (!e || count < 0 || count > 4096 || (count > 0 && !in)) return -1;
  std::vector<musian::Note> notes(static_cast<size_t>(count));
  for (int i = 0; i < count; ++i) {
    const MusianNoteEx& x = in[i];
    if (x.size != sizeof(MusianNoteEx) || x.version != MUSIAN_NOTE_EX_VERSION) return -1;
    if (x.start_ticks < 0 || x.length_ticks < 1 || x.pitch > 127 || !inRange(x.velocity, 0.f, 1.f) ||
        !inRange(x.pan, -1.f, 1.f) || !inRange(x.release, 0.f, 1.f) || !inRange(x.mod_x, -1.f, 1.f) ||
        !inRange(x.mod_y, -1.f, 1.f) || !inRange(x.fine_pitch, -1.f, 1.f) || x.muted > 1 || x.slide > 1 ||
        x.porta > 1 || x.color >= musian::Note::kColors)
      return -1;
    musian::Note& n = notes[static_cast<size_t>(i)];
    n.start = x.start_ticks;
    n.length = x.length_ticks;
    n.pitch = x.pitch;
    n.velocity = x.velocity;
    n.muted = x.muted != 0;
    n.pan = x.pan;
    n.release = x.release;
    n.modX = x.mod_x;
    n.modY = x.mod_y;
    n.finePitch = x.fine_pitch;
    n.slide = x.slide != 0;
    n.porta = x.porta != 0;
    n.color = x.color;
  }
  return e->engine.setChannelNoteList(pattern, ch, std::move(notes));
}
}  // namespace

int musian_set_channel_notes_ex(MusianEngine* e, int ch, const MusianNoteEx* notes, int count) {
  return guarded<int>(-1, [&] { return setNotesEx(e, -1, ch, notes, count); });
}
int musian_set_channel_notes_ex_in(MusianEngine* e, int pattern, int ch, const MusianNoteEx* notes, int count) {
  return guarded<int>(-1, [&] { return pattern < 0 ? -1 : setNotesEx(e, pattern, ch, notes, count); });
}
namespace {
static_assert(sizeof(MusianStepEx) == 40, "MusianStepEx layout is part of the ABI");
static_assert(offsetof(MusianStepEx, velocity) == 8 && offsetof(MusianStepEx, release) == 12 &&
                  offsetof(MusianStepEx, fine_pitch) == 16 && offsetof(MusianStepEx, mod_x) == 20 &&
                  offsetof(MusianStepEx, mod_y) == 24 && offsetof(MusianStepEx, pan) == 28 &&
                  offsetof(MusianStepEx, shift) == 32 && offsetof(MusianStepEx, pitch) == 36 &&
                  offsetof(MusianStepEx, rep) == 37 && offsetof(MusianStepEx, on) == 38,
              "MusianStepEx field offsets are part of the ABI (Dart mirrors them)");
int setStepEx(MusianEngine* e, int pattern, int ch, int step, const MusianStepEx* x) {
  if (!e || !x || x->size != sizeof(MusianStepEx) || x->version != MUSIAN_STEP_EX_VERSION) return -1;
  if (x->pitch > 127 || x->rep > musian::StepProps::kMaxRep || x->on > 1 || !inRange(x->velocity, 0.f, 1.f) ||
      !inRange(x->release, 0.f, 1.f) || !inRange(x->fine_pitch, -1.f, 1.f) || !inRange(x->mod_x, -1.f, 1.f) ||
      !inRange(x->mod_y, -1.f, 1.f) || !inRange(x->pan, -1.f, 1.f) || !inRange(x->shift, 0.f, 1.f))
    return -1;
  musian::StepProps p;
  p.pitch = x->pitch;
  p.rep = x->rep;
  p.velocity = x->velocity;
  p.release = x->release;
  p.finePitch = x->fine_pitch;
  p.modX = x->mod_x;
  p.modY = x->mod_y;
  p.pan = x->pan;
  p.shift = x->shift;
  return e->engine.setStepExIn(pattern, ch, step, x->on != 0, p);
}
}  // namespace

int musian_set_step_ex(MusianEngine* e, int ch, int step, const MusianStepEx* s) {
  return guarded<int>(-1, [&] { return setStepEx(e, -1, ch, step, s); });
}
int musian_set_step_ex_in(MusianEngine* e, int pattern, int ch, int step, const MusianStepEx* s) {
  return guarded<int>(-1, [&] { return pattern < 0 ? -1 : setStepEx(e, pattern, ch, step, s); });
}
int musian_get_step_ex_in(MusianEngine* e, int pattern, int ch, int step, MusianStepEx* out) {
  return guarded<int>(-1, [&] {
    if (!e || !out || out->size != sizeof(MusianStepEx) || out->version != MUSIAN_STEP_EX_VERSION) return -1;
    bool on = false;
    musian::StepProps p;
    const int r = e->engine.stepExIn(pattern, ch, step, &on, &p);
    if (r != 0) return r;
    out->on = on ? 1 : 0;
    out->pitch = p.pitch;
    out->rep = p.rep;
    out->velocity = p.velocity;
    out->release = p.release;
    out->fine_pitch = p.finePitch;
    out->mod_x = p.modX;
    out->mod_y = p.modY;
    out->pan = p.pan;
    out->shift = p.shift;
    out->reserved = 0;
    return 0;
  });
}
int musian_add_layer_channel(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.addLayerChannel() : -1; });
}
int musian_set_layer_children(MusianEngine* e, int layer, const int* ids, int count) {
  return guarded<int>(-1, [&] { return e ? e->engine.setLayerChildren(layer, ids, count) : -1; });
}
int musian_layer_children(MusianEngine* e, int layer, int* out, int cap) {
  return guarded<int>(-1, [&] { return e ? e->engine.layerChildren(layer, out, cap) : -1; });
}
int musian_preview_note(MusianEngine* e, int ch, int pitch, float velocity) {
  return guarded<int>(-1, [&] { return e ? e->engine.previewNote(ch, pitch, velocity) : -1; });
}
int musian_add_synth_channel(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.addSynthChannel() : -1; });
}
int musian_synth_param(MusianEngine* e, int ch, int param, float value01) {
  return guarded<int>(-1, [&] { return e ? e->engine.synthParam(ch, param, value01) : -1; });
}
int musian_add_instrument_channel(MusianEngine* e, int type) {
  return guarded<int>(-1, [&] { return e ? e->engine.addInstrumentChannel(type) : -1; });
}
int musian_instrument_type(MusianEngine* e, int ch) {
  return guarded<int>(-1, [&] { return e ? e->engine.instrumentType(ch) : -1; });
}
int musian_instrument_param(MusianEngine* e, int ch, int param, float value01) {
  return guarded<int>(-1, [&] { return e ? e->engine.instrumentParam(ch, param, value01) : -1; });
}
float musian_instrument_get(MusianEngine* e, int ch, int param) {
  return guarded<float>(std::numeric_limits<float>::quiet_NaN(), [&] {
    return e ? e->engine.instrumentGet(ch, param) : std::numeric_limits<float>::quiet_NaN();
  });
}
int musian_pad_set_layer(MusianEngine* e, int ch, int pad, int layer, const char* path, float vel_lo, float vel_hi) {
  return guarded<int>(-4, [&] {
    if (!e) return -4;
    if (!path) return e->engine.padSetLayer(ch, pad, layer, nullptr, vel_lo, vel_hi);
    const std::string p(path);
    return e->engine.padSetLayer(ch, pad, layer, &p, vel_lo, vel_hi);
  });
}
int musian_pad_clear_layer(MusianEngine* e, int ch, int pad, int layer) {
  return guarded<int>(-1, [&] { return e ? e->engine.padClearLayer(ch, pad, layer) : -1; });
}
int musian_pad_set_insert(MusianEngine* e, int ch, int pad, int insert) {
  return guarded<int>(-1, [&] { return e ? e->engine.padSetInsert(ch, pad, insert) : -1; });
}
int musian_preview_pad(MusianEngine* e, int ch, int pad, float velocity) {
  return guarded<int>(-1, [&] { return e ? e->engine.previewPad(ch, pad, velocity) : -1; });
}
int musian_instrument_param_count(int type) { return musian::instrumentParamCount(type); }
float musian_instrument_param_default(int type, int param) { return musian::instrumentParamDefault(type, param); }
int musian_synth_param_count(void) { return musian::synth::kParamCount; }
int musian_set_stretch_enabled(MusianEngine* e, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.setStretchEnabled(on != 0) : -1; });
}
int musian_set_original_bpm(MusianEngine* e, int id, int is_channel, double bpm) {
  return guarded<int>(-1, [&] { return e ? e->engine.setOriginalBpm(id, is_channel != 0, bpm) : -1; });
}
int musian_clip_region(MusianEngine* e, int id, int64_t* off, int64_t* len, int64_t* buf) {
  return guarded<int>(-1, [&] { return e ? e->engine.clipRegion(id, off, len, buf) : -1; });
}
int64_t musian_stretch_generation(MusianEngine* e) {
  return guarded<int64_t>(0, [&] { return e ? static_cast<int64_t>(e->engine.stretchGeneration()) : int64_t{0}; });
}
int64_t musian_position(MusianEngine* e) { return guarded<int64_t>(0, [&] { return e ? e->engine.position() : int64_t{0}; }); }
void musian_master_peak(MusianEngine* e, float* l, float* r) {
  if (e) {
    e->engine.masterPeak(l, r);  // noexcept in practice: atomics only
  } else {
    if (l) *l = 0.f;
    if (r) *r = 0.f;
  }
}
int musian_set_insert_volume(MusianEngine* e, int i, float v) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertVolume(i, v) : -1; });
}
int musian_set_insert_pan(MusianEngine* e, int i, float p) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertPan(i, p) : -1; });
}
int musian_set_insert_mute(MusianEngine* e, int i, int m) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertMute(i, m != 0) : -1; });
}
int musian_set_insert_solo(MusianEngine* e, int i, int s) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertSolo(i, s != 0) : -1; });
}
int musian_set_insert_stereo_sep(MusianEngine* e, int i, float sep) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertStereoSep(i, sep) : -1; });
}
int musian_set_insert_phase_invert(MusianEngine* e, int i, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertPhaseInvert(i, on != 0) : -1; });
}
int musian_set_insert_swap(MusianEngine* e, int i, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertSwap(i, on != 0) : -1; });
}
int musian_set_insert_eq(MusianEngine* e, int i, int band, float freq_hz, float gain_db) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertEq(i, band, freq_hz, gain_db) : -1; });
}
int musian_insert_count(void) { return musian::Mixer::kInserts; }
int musian_set_eq_q(MusianEngine* e, int insert, int band, float q) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertEqQ(insert, band, q) : -1; });
}
int musian_set_insert_delay(MusianEngine* e, int insert, float ms) {
  return guarded<int>(-1, [&] { return e ? e->engine.setInsertDelay(insert, ms) : -1; });
}
int musian_set_send_pre(MusianEngine* e, int src, int dst, int pre) {
  return guarded<int>(-1, [&] { return e ? e->engine.mixerSendPre(src, dst, pre != 0) : -1; });
}
int musian_route_channel(MusianEngine* e, int ch, int insert) {
  return guarded<int>(-1, [&] { return e ? e->engine.routeChannel(ch, insert) : -1; });
}
int musian_route_track(MusianEngine* e, int track, int insert) {
  return guarded<int>(-1, [&] { return e ? e->engine.routeTrack(track, insert) : -1; });
}
int musian_mixer_peaks(MusianEngine* e, float* out) {
  return guarded<int>(-1, [&] { return e ? e->engine.mixerPeaks(out) : -1; });
}
int musian_fx_set(MusianEngine* e, int insert, int slot, int type) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxSet(insert, slot, type) : -1; });
}
int musian_fx_param(MusianEngine* e, int insert, int slot, int param, float value01) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxParam(insert, slot, param, value01) : -1; });
}
int musian_fx_mix(MusianEngine* e, int insert, int slot, float mix) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxMix(insert, slot, mix) : -1; });
}
int musian_fx_enable(MusianEngine* e, int insert, int slot, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxEnable(insert, slot, on != 0) : -1; });
}
int musian_fx_slots_enable(MusianEngine* e, int insert, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxSlotsEnable(insert, on != 0) : -1; });
}
int musian_fx_move(MusianEngine* e, int insert, int from, int to) {
  return guarded<int>(-1, [&] { return e ? e->engine.fxMove(insert, from, to) : -1; });
}
int musian_mixer_send(MusianEngine* e, int src, int dst, float level, int sidechain) {
  return guarded<int>(-1, [&] { return e ? e->engine.mixerSend(src, dst, level, sidechain != 0) : -1; });
}
int musian_mixer_to_master(MusianEngine* e, int insert, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.mixerToMaster(insert, on != 0) : -1; });
}
int musian_scope_watch(MusianEngine* e, int insert, int slot, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.scopeWatch(insert, slot, on != 0) : -1; });
}
int musian_scope_read(MusianEngine* e, int insert, int slot, int64_t* pos, float* lr, int frames) {
  return guarded<int>(-1, [&] { return e ? e->engine.scopeRead(insert, slot, pos, lr, frames) : -1; });
}
int musian_scope_spectrum(MusianEngine* e, int insert, int slot, float* db, int bins, int fft_size) {
  return guarded<int>(-1, [&] { return e ? e->engine.scopeSpectrum(insert, slot, db, bins, fft_size) : -1; });
}
int musian_loudness(MusianEngine* e, int insert, int slot, MusianLoudness* out) {
  if (!e || !out) return -1;
  return guarded<int>(-1, [&] {
    musian::LoudnessMeter::Values v;
    const int r = e->engine.loudness(insert, slot, &v);
    if (r >= 0)
      *out = {v.momentary, v.shortTerm, v.integrated, v.truePeak, v.peak[0], v.peak[1], v.rms[0], v.rms[1]};
    return r;
  });
}
int musian_loudness_reset(MusianEngine* e, int insert, int slot) {
  return guarded<int>(-1, [&] { return e ? e->engine.loudnessReset(insert, slot) : -1; });
}
int musian_cpu_load(MusianEngine* e, MusianCpuLoad* out) {
  if (!e || !out) return -1;
  const musian::LoadMeter::Cpu c = e->engine.cpuLoad();
  *out = {c.average, c.peak, c.late};
  return 0;
}
int musian_cpu_detail(MusianEngine* e, int on) {
  if (!e) return -1;
  e->engine.setCpuDetail(on != 0);
  return 0;
}
int musian_cpu_items(MusianEngine* e, MusianLoadItem* out, int cap) {
  if (!e || !out || cap < 0) return -1;
  return guarded<int>(-1, [&] {
    const auto items = e->engine.cpuItems();
    const int n = static_cast<int>(std::min(items.size(), static_cast<size_t>(cap)));
    for (int k = 0; k < n; ++k) {
      const auto& it = items[static_cast<size_t>(k)];
      out[k] = {static_cast<int32_t>(it.kind), it.id, it.slot, it.load};
    }
    return n;
  });
}
int musian_fx_param_count(int type) { return musian::fxParamCount(type); }
void musian_render_offline(MusianEngine* e, float* out_interleaved, int frames) {
  guardedVoid([&] { if (e) e->engine.renderOffline(out_interleaved, frames); });
}

int musian_export_start(MusianEngine* e, const char* path, int format, int channels, int range, int tail,
                        int split) {
  return guarded<int>(-1, [&] {
    return e && path ? e->engine.exportStart(path, format, channels, range, tail, split != 0) : -1;
  });
}
float musian_export_progress(MusianEngine* e) {
  return guarded<float>(0.f, [&] { return e ? e->engine.exportProgress() : 0.f; });
}
int musian_export_state(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.exportState() : -1; });
}
int musian_export_cancel(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.exportCancel() : -1; });
}
int musian_export_files(MusianEngine* e, char* buf, int bufLen) {
  return guarded<int>(-1, [&] {
    if (!e) return -1;
    const std::string s = e->engine.exportFiles();
    if (buf && bufLen > 0) {
      const size_t n = std::min(s.size(), static_cast<size_t>(bufLen - 1));
      std::memcpy(buf, s.data(), n);
      buf[n] = 0;
    }
    return static_cast<int>(s.size());
  });
}
int musian_export_set_insert_name(MusianEngine* e, int insert, const char* name) {
  return guarded<int>(-1, [&] { return e && name ? e->engine.setInsertName(insert, name) : -1; });
}
namespace {
int copyOut(const std::string& s, char* buf, int len) {
  if (buf && len > 0) {
    const size_t n = std::min(s.size(), static_cast<size_t>(len - 1));
    std::memcpy(buf, s.data(), n);
    buf[n] = 0;
  }
  return static_cast<int>(s.size());
}
}  // namespace
int musian_set_pan_law(MusianEngine* e, int law) {
  return guarded<int>(-1, [&] { return e ? e->engine.setPanLaw(law) : -1; });
}
int musian_output_device_count(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.outputDeviceCount() : -1; });
}
int musian_output_device_info(MusianEngine* e, int index, char* idBuf, int idLen, char* nameBuf, int nameLen,
                              int* isDefault, int* mixRate) {
  return guarded<int>(-1, [&] {
    musian::OutputDeviceInfo d;
    if (!e || e->engine.outputDeviceInfo(index, &d) != 0) return -1;
    copyOut(d.id, idBuf, idLen);
    copyOut(d.name, nameBuf, nameLen);
    if (isDefault) *isDefault = d.isDefault ? 1 : 0;
    if (mixRate) *mixRate = d.mixRate;
    return 0;
  });
}
int musian_output_caps(MusianEngine* e, const char* id, int mode, MusianOutputCaps* out) {
  return guarded<int>(MUSIAN_OUTPUT_FAILED, [&]() -> int {
    if (!e || !out || mode < 0 || mode > 2) return MUSIAN_OUTPUT_BAD_ARGS;
    musian::OutputCaps c;
    const int r = e->engine.outputCaps(id ? id : "", static_cast<musian::OutputMode>(mode), &c);
    *out = {c.minFrames, c.maxFrames, c.stepFrames, c.defaultFrames, c.rates};
    return r;
  });
}
int musian_set_output(MusianEngine* e, const char* id, int mode, int bufferFrames) {
  return guarded<int>(MUSIAN_OUTPUT_FAILED, [&]() -> int {
    if (!e || mode < 0 || mode > 2) return MUSIAN_OUTPUT_BAD_ARGS;
    return e->engine.setOutput({id ? id : "", static_cast<musian::OutputMode>(mode), bufferFrames});
  });
}
int musian_output_poll(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.pollOutput() : -1; });
}
int musian_output_info(MusianEngine* e, MusianOutputInfo* out, char* idBuf, int idLen, char* nameBuf, int nameLen) {
  return guarded<int>(-1, [&] {
    if (!e) return -1;
    const musian::OutputInfo i = e->engine.outputInfo();
    if (out)
      *out = {i.state, i.reason, static_cast<int32_t>(i.mode), i.bufferFrames, i.latencyFrames, e->engine.sampleRate()};
    copyOut(i.id, idBuf, idLen);
    copyOut(i.name, nameBuf, nameLen);
    return 0;
  });
}
int musian_input_device_count(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.inputDeviceCount() : -1; });
}
int musian_input_device_info(MusianEngine* e, int index, char* idBuf, int idLen, char* nameBuf, int nameLen,
                             int* channels, int* isDefault) {
  return guarded<int>(-1, [&] {
    musian::InputDeviceInfo d;
    if (!e || e->engine.inputDeviceInfo(index, &d) != 0) return -1;
    copyOut(d.id, idBuf, idLen);
    copyOut(d.name, nameBuf, nameLen);
    if (channels) *channels = d.channels;
    if (isDefault) *isDefault = d.isDefault ? 1 : 0;
    return 0;
  });
}
int musian_record_set_notes(MusianEngine* e, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.recordSetNotes(on != 0) : -1; });
}
int musian_record_set_audio(MusianEngine* e, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.recordSetAudio(on != 0) : -1; });
}
int musian_midi_in_rescan(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiInRescan() : -1; });
}
int musian_midi_in_listed(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiInListed() : -1; });
}
int musian_live_note_on(MusianEngine* e, int ch, int pitch, float velocity) {
  return guarded<int>(-1, [&] { return e ? e->engine.liveNoteOn(ch, pitch, velocity) : -1; });
}
int musian_live_note_off(MusianEngine* e, int ch, int pitch) {
  return guarded<int>(-1, [&] { return e ? e->engine.liveNoteOff(ch, pitch) : -1; });
}
int musian_live_panic(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.livePanic() : -1; });
}
int musian_midi_in_count(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiInCount() : -1; });
}
int musian_midi_in_info(MusianEngine* e, int index, char* idBuf, int idLen, char* nameBuf, int nameLen, int* handle) {
  return guarded<int>(-1, [&] {
    musian::MidiInInfo d;
    int h = 0;
    if (!e || e->engine.midiInInfo(index, &d, &h) != 0) return -1;
    copyOut(d.id, idBuf, idLen);
    copyOut(d.name, nameBuf, nameLen);
    if (handle) *handle = h;
    return 0;
  });
}
int musian_midi_in_open(MusianEngine* e, const char* id) {
  return guarded<int>(-4, [&] { return e && id ? e->engine.midiInOpen(id) : -1; });
}
int musian_midi_in_close(MusianEngine* e, int handle) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiInClose(handle) : -1; });
}
int musian_midi_in_state(MusianEngine* e, int handle) {
  return guarded<int>(0, [&] { return e ? e->engine.midiInState(handle) : 0; });
}
int musian_midi_in_config(MusianEngine* e, int handle, int curve, float bend) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiInConfig(handle, curve, bend) : -1; });
}
int musian_midi_set_target(MusianEngine* e, int ch) {
  return guarded<int>(-1, [&] { return e ? e->engine.midiSetTarget(ch) : -1; });
}
static_assert(sizeof(MusianMidiEvent) == 72 && offsetof(MusianMidiEvent, type) == 24 &&
                  offsetof(MusianMidiEvent, value) == 40,
              "MusianMidiEvent layout is part of the ABI");
int musian_midi_poll(MusianEngine* e, MusianMidiEvent* out, int cap) {
  return guarded<int>(-1, [&] {
    if (!e || !out || cap < 0) return -1;
    int n = 0;
    musian::LiveStamp buf[64];
    while (n < cap) {
      const int got = e->engine.midiPoll(buf, std::min(cap - n, 64));
      for (int i = 0; i < got; ++i) {
        const musian::LiveStamp& s = buf[i];
        out[n++] = {s.frame, s.tick,    s.clock, s.type, s.device,  s.midiChannel,        s.data, s.value,
                    s.channel, s.state, s.pass,  s.pattern, s.forced ? 1 : 0, s.note, 0};
      }
      if (got < 64) break;
    }
    return n;
  });
}
int64_t musian_midi_dropped(MusianEngine* e) {
  return guarded<int64_t>(-1, [&] { return e ? e->engine.midiDropped() : int64_t{-1}; });
}
int musian_insert_set_input(MusianEngine* e, int insert, const char* deviceIdUtf8, int mode) {
  return guarded<int>(-1, [&] {
    if (!e) return -1;
    if (!deviceIdUtf8) return e->engine.insertSetInput(insert, nullptr, mode);
    const std::string id(deviceIdUtf8);
    return e->engine.insertSetInput(insert, &id, mode);
  });
}
int musian_insert_arm(MusianEngine* e, int insert, int armed) {
  return guarded<int>(-1, [&] { return e ? e->engine.insertArm(insert, armed != 0) : -1; });
}
int musian_insert_monitor(MusianEngine* e, int insert, int on) {
  return guarded<int>(-1, [&] { return e ? e->engine.insertMonitor(insert, on != 0) : -1; });
}
int musian_record_set(MusianEngine* e, int on, int countIn) {
  return guarded<int>(-1, [&] { return e ? e->engine.recordSet(on != 0, countIn != 0) : -1; });
}
int musian_record_state(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.recordState() : -1; });
}
int musian_record_takes(MusianEngine* e, char* buf, int len) {
  return guarded<int>(-1, [&] { return e ? copyOut(e->engine.recordTakes(buf && len > 0 ? static_cast<size_t>(len) : 0), buf, len) : -1; });
}
int64_t musian_record_dropped(MusianEngine* e) {
  return guarded<int64_t>(-1, [&] { return e ? e->engine.recordDropped() : int64_t{-1}; });
}
int musian_set_latency_comp_ms(MusianEngine* e, int ms) {
  return guarded<int>(-1, [&] { return e ? e->engine.setLatencyCompMs(ms) : -1; });
}
int musian_record_discard(MusianEngine* e) {
  return guarded<int>(-1, [&] {
    if (!e) return -1;
    e->engine.discardRecording();
    return 0;
  });
}
int musian_record_check_folder(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.recordCheckFolder() : -1; });
}
int musian_record_trouble(MusianEngine* e) {
  return guarded<int>(0, [&] { return e ? e->engine.recordTrouble() : 0; });
}
int musian_record_trouble_before(MusianEngine* e) {
  return guarded<int>(0, [&] { return e ? e->engine.recordTroubleBefore() : 0; });
}
int musian_record_set_folder(MusianEngine* e, const char* folderUtf8) {
  return guarded<int>(-1, [&] { return e ? e->engine.setRecordFolder(folderUtf8 ? folderUtf8 : "") : -1; });
}
int musian_edit_open(MusianEngine* e, const char* path) {
  return guarded<int>(-1, [&] { return e && path ? e->engine.editOpen(path) : -1; });
}
int musian_edit_close(MusianEngine* e, int h) {
  return guarded<int>(-1, [&] { return e ? e->engine.editClose(h) : -1; });
}
int64_t musian_edit_length(MusianEngine* e, int h) {
  return guarded<int64_t>(-1, [&] { return e ? e->engine.editLength(h) : int64_t{-1}; });
}
int musian_edit_info(MusianEngine* e, int h, int* rate, int* channels) {
  return guarded<int>(-1, [&] { return e ? e->engine.editInfo(h, rate, channels) : -1; });
}
int musian_edit_peaks(MusianEngine* e, int h, int64_t from, int64_t to, float* out, int bins) {
  return guarded<int>(-1, [&] { return e ? e->engine.editPeaks(h, from, to, out, bins) : -1; });
}
int musian_edit_apply(MusianEngine* e, int h, int op, int64_t from, int64_t to, float param) {
  return guarded<int>(-4, [&] { return e ? e->engine.editApply(h, op, from, to, param) : -1; });
}
int musian_edit_undo(MusianEngine* e, int h) {
  return guarded<int>(-4, [&] { return e ? e->engine.editUndo(h) : -1; });
}
int musian_edit_redo(MusianEngine* e, int h) {
  return guarded<int>(-4, [&] { return e ? e->engine.editRedo(h) : -1; });
}
int musian_edit_can_undo(MusianEngine* e, int h) {
  return guarded<int>(-1, [&] { return e ? e->engine.editCanUndo(h) : -1; });
}
int musian_edit_can_redo(MusianEngine* e, int h) {
  return guarded<int>(-1, [&] { return e ? e->engine.editCanRedo(h) : -1; });
}
int musian_edit_preview(MusianEngine* e, int h, int64_t from, int64_t to, int loop) {
  return guarded<int>(-4, [&] { return e ? e->engine.editPreview(h, from, to, loop != 0) : -1; });
}
int musian_edit_preview_stop(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.editPreviewStop() : -1; });
}
int64_t musian_edit_preview_pos(MusianEngine* e) {
  return guarded<int64_t>(-1, [&] { return e ? e->engine.editPreviewPos() : int64_t{-1}; });
}
int musian_edit_save(MusianEngine* e, int h, const char* path) {
  return guarded<int>(-1, [&] { return e && path ? e->engine.editSave(h, path) : -1; });
}
int musian_preview_file(MusianEngine* e, const char* path, float gain) {
  return guarded<int>(-1, [&] { return e && path ? e->engine.previewFile(path, gain) : -1; });
}
int musian_preview_file_stop(MusianEngine* e) {
  return guarded<int>(-1, [&] { return e ? e->engine.previewFileStop() : -1; });
}
int musian_preview_file_gain(MusianEngine* e, float gain) {
  return guarded<int>(-1, [&] { return e ? e->engine.previewFileGain(gain) : -1; });
}
double musian_preview_file_pos(MusianEngine* e) {
  return guarded<double>(-1.0, [&] { return e ? e->engine.previewFilePos() : -1.0; });
}
int musian_file_overview(const char* path, float* out, int bins, int* rate, int* channels, int64_t* frames,
                         const int32_t* cancel) {
  return guarded<int>(-4, [&] { return path ? musian::fileOverview(path, out, bins, rate, channels, frames, cancel) : -1; });
}
}  // extern "C"
