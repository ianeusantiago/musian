#include "engine.h"
#include "musian/musian_engine.h"

struct MusianEngine {
  explicit MusianEngine(int rate) : engine(rate) {}
  musian::Engine engine;
};

extern "C" {

MusianEngine* musian_create(int sample_rate) {
  if (sample_rate <= 0) return nullptr;
  try {
    return new MusianEngine(sample_rate);
  } catch (...) {
    return nullptr;
  }
}
void musian_destroy(MusianEngine* e) { delete e; }
int musian_start_device(MusianEngine* e) { return e ? e->engine.startDevice() : -1; }
void musian_stop_device(MusianEngine* e) { if (e) e->engine.stopDevice(); }
int musian_add_track(MusianEngine* e) { return e ? e->engine.addTrack() : -1; }
int musian_load_clip(MusianEngine* e, int track_id, const char* path, int64_t start_frame) {
  if (!e || !path) return -1;
  return e->engine.loadClip(track_id, path, start_frame);
}
int musian_move_clip(MusianEngine* e, int clip_id, int track_id, int64_t start_frame) {
  return e ? e->engine.moveClip(clip_id, track_id, start_frame) : -1;
}
int musian_remove_clip(MusianEngine* e, int clip_id) { return e ? e->engine.removeClip(clip_id) : -1; }
int64_t musian_clip_length(MusianEngine* e, int clip_id) { return e ? e->engine.clipLength(clip_id) : -1; }
int musian_clip_peaks(MusianEngine* e, int clip_id, float* out_min_max, int bins) {
  return e ? e->engine.clipPeaks(clip_id, out_min_max, bins) : -1;
}
void musian_set_track_volume(MusianEngine* e, int t, float v) { if (e) e->engine.setTrackVolume(t, v); }
void musian_set_track_pan(MusianEngine* e, int t, float p) { if (e) e->engine.setTrackPan(t, p); }
void musian_set_track_mute(MusianEngine* e, int t, int m) { if (e) e->engine.setTrackMute(t, m != 0); }
void musian_set_track_solo(MusianEngine* e, int t, int s) { if (e) e->engine.setTrackSolo(t, s != 0); }
void musian_play(MusianEngine* e) { if (e) e->engine.play(); }
void musian_stop(MusianEngine* e) { if (e) e->engine.stop(); }
int musian_set_bpm(MusianEngine* e, double bpm) { return e ? e->engine.setBpm(bpm) : -1; }
int musian_set_loop(MusianEngine* e, int64_t s, int64_t e_, int enabled) {
  return e ? e->engine.setLoop(s, e_, enabled != 0) : -1;
}
int64_t musian_position(MusianEngine* e) { return e ? e->engine.position() : 0; }
void musian_master_peak(MusianEngine* e, float* l, float* r) {
  if (e) {
    e->engine.masterPeak(l, r);
  } else {
    if (l) *l = 0.f;
    if (r) *r = 0.f;
  }
}
void musian_render_offline(MusianEngine* e, float* out_interleaved, int frames) {
  if (e) e->engine.render(out_interleaved, frames);
}

}  // extern "C"
