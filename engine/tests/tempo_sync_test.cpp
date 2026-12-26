// Tempo-synced devices and the record count-in under a tempo map (plan 22
// final review F1, F3).
#include <gtest/gtest.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <functional>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"
#include "synth/synth_params.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
namespace sp = musian::synth;

namespace {
constexpr int kRate = 48000;

using Map = std::vector<MusianTempoPoint>;
const Map kStepMap = {{0, 120.0, 1}, {384, 60.0, 1}};                 // 60 BPM from frame 96000
const Map kRampMap = {{0, 140.0, 0}, {300, 70.0, 0}, {301, 95.0, 1}};  // ramp, then a step off the 64-frame grid

struct TempoSync : ::testing::Test {
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_tempo_sync_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    e_ = make();
  }
  void TearDown() override {
    musian_destroy(e_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  static MusianEngine* make() {
    MusianEngine* e = musian_create(kRate);
    musian_set_bpm(e, 120.0);
    return e;
  }
  std::string wav(const std::string& name, int frames, const std::function<float(int)>& f) {
    std::vector<float> data(static_cast<size_t>(frames) * 2);
    for (int i = 0; i < frames; ++i) data[static_cast<size_t>(i) * 2] = data[static_cast<size_t>(i) * 2 + 1] = f(i);
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav w;
    EXPECT_TRUE(drwav_init_file_write(&w, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&w, static_cast<drwav_uint64>(frames), data.data());
    drwav_uninit(&w);
    return path;
  }
  int dc(MusianEngine* e, int frames) {
    return musian_add_channel(e, wav("dc" + std::to_string(frames) + ".wav", frames, [](int) { return 0.5f; }).c_str());
  }
  static void notes(MusianEngine* e, int ch, const std::vector<int32_t>& starts, int32_t len) {
    const std::vector<int32_t> l(starts.size(), len);
    const std::vector<uint8_t> p(starts.size(), 72);
    const std::vector<float> v(starts.size(), 1.f);
    ASSERT_EQ(musian_set_channel_notes(e, ch, starts.data(), l.data(), p.data(), v.data(), nullptr,
                                       static_cast<int>(starts.size())),
              0);
  }
  // SONG mode: the pattern (`ticks` long) as one clip at the song start.
  static void song(MusianEngine* e, const Map& map, int ticks) {
    ASSERT_EQ(musian_pattern_set_length(e, 1, ticks / 24), 0);
    ASSERT_EQ(musian_set_tempo_map(e, map.data(), static_cast<int>(map.size())), 0);
    const int t = musian_add_track(e);
    ASSERT_GT(musian_add_pattern_clip(e, t, 1, 0, musian_tick_to_frame(e, ticks), 0), 0);
    musian_set_song_mode(e, 1);
  }
  static std::vector<float> render(MusianEngine* e, int frames, int block = 512) {
    std::vector<float> out(static_cast<size_t>(frames) * 2, 0.f);
    for (int f = 0; f < frames; f += block)
      musian_render_offline(e, out.data() + static_cast<size_t>(f) * 2, std::min(block, frames - f));
    return out;
  }
  // Frames where |left| rises above `level` (from below it).
  static std::vector<int> rises(const std::vector<float>& o, float level) {
    std::vector<int> r;
    bool above = false;
    for (size_t f = 0; f < o.size() / 2; ++f) {
      const bool a = std::fabs(o[f * 2]) > level;
      if (a && !above) r.push_back(static_cast<int>(f));
      above = a;
    }
    return r;
  }
  // Peak of |left| over consecutive windows (a carrier's envelope), as stereo frames.
  static std::vector<float> envelope(const std::vector<float>& o, int win) {
    std::vector<float> r;
    for (size_t f = 0; f + static_cast<size_t>(win) <= o.size() / 2; f += static_cast<size_t>(win)) {
      float pk = 0;
      for (int i = 0; i < win; ++i) pk = std::max(pk, std::fabs(o[(f + static_cast<size_t>(i)) * 2]));
      r.push_back(pk);
      r.push_back(pk);
    }
    return r;
  }
  // Delay on the Master insert: no feedback, no ping-pong; time index 0..8.
  static void delay(MusianEngine* e, int timeIndex, float feedback = 0.f) {
    ASSERT_EQ(musian_fx_set(e, 0, 0, 2), 0);
    ASSERT_EQ(musian_fx_param(e, 0, 0, 0, static_cast<float>(timeIndex) / 8.f), 0);
    ASSERT_EQ(musian_fx_param(e, 0, 0, 1, feedback), 0);
    ASSERT_EQ(musian_fx_param(e, 0, 0, 2, 0.f), 0);
  }
  static void ins(MusianEngine* e, int ch, int target, int param, float v) {
    ASSERT_EQ(musian_channel_ins_param(e, ch, target, param, v), 0) << target << " " << param;
  }
  // Volume LFO of a sampler channel: square, synced to one beat.
  static void beatLfo(MusianEngine* e, int ch, int global) {
    ins(e, ch, 1, 20, 1.f);
    ins(e, ch, 1, 21, static_cast<float>(std::log(32.0) / std::log(128.0)));  // 1/4 bar
    ins(e, ch, 1, 24, 2.f);
    ins(e, ch, 1, 25, 1.f);
    ins(e, ch, 1, 26, static_cast<float>(global));
  }
  static int lfoSynth(MusianEngine* e) {
    const int ch = musian_add_synth_channel(e);
    auto set = [&](int p, float v) { EXPECT_EQ(musian_synth_param(e, ch, p, v), 0) << p; };
    set(sp::kOsc1Wave, sp::normChoice(sp::kWaveSine, sp::kWaveCount));
    set(sp::kLfoShape, sp::normChoice(sp::kLfoSquare, sp::kLfoShapeCount));
    set(sp::kLfoTarget, sp::normChoice(sp::kTargetVolume, sp::kTargetCount));
    set(sp::kLfoTempo, 1.f);
    set(sp::kLfoSync, sp::normChoice(sp::kSyncQuarter, sp::kSyncCount));
    set(sp::kLfoAmount, 1.f);
    return ch;
  }
  // Every synced device at once.
  void everything(MusianEngine* e) {
    delay(e, 3, 0.5f);
    const int a = dc(e, 3000);
    notes(e, a, {0, 96, 290, 384, 500}, 24);
    const int b = dc(e, 6 * kRate);
    beatLfo(e, b, 1);
    ins(e, b, 1, 0, 1.f);   // volume envelope, synced, half-beat attack
    ins(e, b, 1, 2, static_cast<float>(std::cbrt(0.05)));
    ins(e, b, 1, 6, static_cast<float>(std::cbrt(0.05)));
    ins(e, b, 1, 11, 1.f);
    notes(e, b, {48, 310}, 200);
    notes(e, lfoSynth(e), {0, 330}, 280);
  }
  std::vector<float> exportWav(MusianEngine* e, int range, int tail = 1) {
    const std::string path = (dir_ / "x.wav").string();
    EXPECT_EQ(musian_export_start(e, path.c_str(), 2, 2, range, tail, 0), 0);
    for (int i = 0; i < 30000 && musian_export_state(e) == 1; ++i)
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    EXPECT_EQ(musian_export_state(e), 2);
    return wavtest::read(dir_ / "x.wav").floats;
  }
  static void expectSame(const std::vector<float>& a, const std::vector<float>& b, const char* what) {
    ASSERT_EQ(a.size(), b.size()) << what;
    for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << what << " frame " << i / 2;
  }
  fs::path dir_;
  MusianEngine* e_ = nullptr;
};
}  // namespace

TEST_F(TempoSync, StretchedClipUpToTwoFramesBeforeAStepUsesTheNewTempo) {
  // Final review F1: 95 BPM, step to 60 at tick 1536 = frame 485053.
  ASSERT_EQ(musian_set_bpm(e_, 95.0), 0);
  const Map m = {{0, 95.0, 1}, {1536, 60.0, 1}};
  ASSERT_EQ(musian_set_tempo_map(e_, m.data(), 2), 0);
  ASSERT_EQ(musian_tick_to_frame(e_, 1536), 485053);
  const std::string path = wav("loop.wav", kRate, [](int i) { return 0.5f * static_cast<float>(std::sin(i * 0.05)); });
  const int t = musian_add_track(e_);
  std::vector<int> ids;
  for (int back : {0, 1, 2, 10}) {
    ids.push_back(musian_load_clip(e_, t, path.c_str(), 485053 - back));
    ASSERT_EQ(musian_set_original_bpm(e_, ids.back(), 0, 95.0), 0);
  }
  auto len = [&](int id) {
    int64_t o = 0, l = 0, b = 0;
    EXPECT_EQ(musian_clip_region(e_, id, &o, &l, &b), 0);
    return static_cast<double>(l);
  };
  const double slow = kRate * 95.0 / 60.0;
  for (int i = 0; i < 5000 && std::max({slow - len(ids[0]), slow - len(ids[1]), slow - len(ids[2])}) > 500; ++i)
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  for (int i = 0; i < 3; ++i) EXPECT_NEAR(len(ids[static_cast<size_t>(i)]), slow, 500) << i;
  EXPECT_EQ(len(ids[3]), kRate);  // clearly before the step
}

TEST_F(TempoSync, EchoOfANoteOnTheStepUsesTheNewTempo) {
  ASSERT_EQ(musian_set_bpm(e_, 95.0), 0);
  const int ch = dc(e_, 100);
  notes(e_, ch, {384}, 24);
  ASSERT_EQ(musian_channel_misc_param(e_, ch, 13, 1.f), 0);  // one echo
  ASSERT_EQ(musian_channel_misc_param(e_, ch, 14, 4.f), 0);  // a beat later
  song(e_, {{0, 95.0, 1}, {384, 60.0, 1}}, 768);
  musian_play(e_);
  const auto on = rises(render(e_, 200000), 0.01f);
  ASSERT_EQ(on.size(), 2u);
  EXPECT_EQ(on[0], 121263);  // rounded down: just before the exact step
  EXPECT_NEAR(on[1] - on[0], 48000, 2);
}

TEST_F(TempoSync, DelayEchoSpacingFollowsTheMap) {
  delay(e_, 5);  // 1/4
  notes(e_, dc(e_, 100), {0, 576}, 24);
  song(e_, kStepMap, 960);
  musian_play(e_);
  const auto on = rises(render(e_, 300000), 0.05f);
  ASSERT_EQ(on.size(), 4u);
  EXPECT_NEAR(on[1] - on[0], 24000, 2);  // a beat at 120
  EXPECT_EQ(on[2], 192000);
  // A beat at 60; the float glide settles up to 5 samples (0.1 ms) short.
  EXPECT_NEAR(on[3] - on[2], 48000, 6);
}

TEST_F(TempoSync, DelayTimeGlidesWithoutClicks) {
  delay(e_, 5);
  const int ch = musian_add_channel(
      e_, wav("sine.wav", 5 * kRate, [](int i) { return 0.5f * static_cast<float>(std::sin(i * 2 * 3.14159265358979 * 97.3 / kRate)); })
              .c_str());
  notes(e_, ch, {0}, 960);
  song(e_, kStepMap, 960);
  musian_play(e_);
  const auto o = render(e_, 200000);
  auto delta = [&](int a, int b) {
    float d = 0;
    for (int f = a; f < b; ++f) d = std::max(d, std::fabs(o[static_cast<size_t>(f) * 2] - o[static_cast<size_t>(f - 1) * 2]));
    return d;
  };
  const float steady = delta(60000, 90000);
  // The read head runs up to ~10x while it glides: a smooth sine, not a jump.
  EXPECT_LT(delta(95000, 120000), 0.5f * 0.2f);
  EXPECT_GT(delta(95000, 120000), 2.f * steady);  // it does glide
  EXPECT_LT(delta(150000, 200000), 1.2f * 2.f * steady);
}

TEST_F(TempoSync, SamplerLfoRateFollowsTheMap) {
  for (int global : {0, 1}) {
    MusianEngine* e = make();
    const int ch = dc(e, 8 * kRate);
    beatLfo(e, ch, global);
    notes(e, ch, {0}, 960);
    song(e, kStepMap, 960);
    musian_play(e);
    const auto on = rises(render(e, 300000), 0.2f);
    std::vector<int> fast, slow;
    for (size_t i = 1; i < on.size(); ++i) {
      if (on[i] < 95000) fast.push_back(on[i] - on[i - 1]);
      else if (on[i - 1] > 97000) slow.push_back(on[i] - on[i - 1]);
    }
    ASSERT_GE(fast.size(), 2u) << global;
    ASSERT_GE(slow.size(), 2u) << global;
    for (int d : fast) EXPECT_NEAR(d, 24000, 100) << global;
    for (int d : slow) EXPECT_NEAR(d, 48000, 100) << global;
    musian_destroy(e);
  }
}

TEST_F(TempoSync, SamplerEnvelopeFollowsTheMap) {
  const int ch = dc(e_, 4 * kRate);
  ins(e_, ch, 1, 0, 1.f);
  ins(e_, ch, 1, 2, static_cast<float>(std::cbrt(0.1)));  // attack: one beat
  ins(e_, ch, 1, 11, 1.f);
  notes(e_, ch, {0, 576}, 200);
  song(e_, kStepMap, 960);
  musian_play(e_);
  const auto o = render(e_, 300000);
  const float full = std::fabs(o[2 * 40000]);  // sustain of the first note
  ASSERT_GT(full, 0.05f);
  const auto half = rises(o, full * 0.5f);
  ASSERT_EQ(half.size(), 2u);
  EXPECT_NEAR(half[0], 12000, 200);
  EXPECT_NEAR(half[1] - 192000, 24000, 200);
}

TEST_F(TempoSync, SynthLfoRateFollowsTheMap) {
  notes(e_, lfoSynth(e_), {0}, 960);
  song(e_, kStepMap, 960);
  musian_play(e_);
  constexpr int kWin = 240;
  const auto env = envelope(render(e_, 300000), kWin);
  const float pk = *std::max_element(env.begin(), env.end());
  const auto on = rises(env, pk * 0.5f);
  std::vector<int> fast, slow;
  for (size_t i = 1; i < on.size(); ++i) {
    if (on[i] * kWin < 95000) fast.push_back((on[i] - on[i - 1]) * kWin);
    else if (on[i - 1] * kWin > 97000) slow.push_back((on[i] - on[i - 1]) * kWin);
  }
  ASSERT_GE(fast.size(), 2u);
  ASSERT_GE(slow.size(), 1u);
  for (int d : fast) EXPECT_NEAR(d, 24000, 2 * kWin);
  for (int d : slow) EXPECT_NEAR(d, 48000, 2 * kWin);
}

TEST_F(TempoSync, LfoIntegratesARamp) {
  // 120 -> 60 over 8 beats: the global LFO keeps one cycle per beat.
  const int ch = dc(e_, 12 * kRate);
  beatLfo(e_, ch, 1);
  notes(e_, ch, {0}, 960);
  song(e_, {{0, 120.0, 0}, {768, 60.0, 0}}, 960);
  musian_play(e_);
  const auto on = rises(render(e_, static_cast<int>(musian_tick_to_frame(e_, 800))), 0.2f);
  ASSERT_EQ(on.size(), 9u);
  for (int i = 0; i < 9; ++i)
    EXPECT_NEAR(on[static_cast<size_t>(i)], static_cast<double>(musian_tick_to_frame(e_, 96.0 * i)), 150) << i;
}

TEST_F(TempoSync, SyncedDevicesDoNotDependOnTheBlockSizeAndMatchTheExport) {
  for (const Map& map : {kStepMap, kRampMap}) {
    int frames = 0;
    auto live = [&](int block) {
      MusianEngine* e = make();
      everything(e);
      song(e, map, 768);
      frames = static_cast<int>(musian_tick_to_frame(e, 768));
      musian_play(e);
      auto o = render(e, frames, block);
      musian_destroy(e);
      return o;
    };
    const auto a = live(64);
    expectSame(a, live(512), "512");
    expectSame(a, live(1024), "1024");
    expectSame(a, live(333), "333");
    MusianEngine* e = make();
    everything(e);
    song(e, map, 768);
    // The export starts with settled synth parameters, a new engine playing
    // live glides to them: equal but for that (inaudible) rest.
    const auto x = exportWav(e, 0);
    ASSERT_EQ(x.size(), a.size());
    for (size_t i = 0; i < a.size(); ++i) ASSERT_NEAR(x[i], a[i], 1e-6) << "export frame " << i / 2;
    musian_destroy(e);
  }
}

TEST_F(TempoSync, ExportAfterPlayingAnotherTempoStartsTheDelayAtItsOwn) {
  auto setup = [&](MusianEngine* e) {
    delay(e, 3, 0.5f);
    notes(e, dc(e, 3000), {0, 96, 290, 384, 500}, 24);
    song(e, kStepMap, 768);
    musian_play(e);
  };
  setup(e_);
  const auto a = render(e_, static_cast<int>(musian_tick_to_frame(e_, 768)));
  MusianEngine* e = make();
  setup(e);
  render(e, 150000, 500);  // stands in the 60 BPM zone
  expectSame(a, exportWav(e, 0), "export");
  musian_destroy(e);
}

TEST_F(TempoSync, PatternModeWithAMapAnyBlockSize) {
  auto live = [&](int block) {
    MusianEngine* e = make();
    everything(e);
    EXPECT_EQ(musian_pattern_set_length(e, 1, 22), 0);  // 528 ticks
    EXPECT_EQ(musian_set_tempo_map(e, kRampMap.data(), 3), 0);
    musian_play(e);
    auto o = render(e, static_cast<int>(2 * musian_tick_to_frame(e, 528) + 30000), block);
    musian_destroy(e);
    return o;
  };
  const auto a = live(64);
  expectSame(a, live(512), "512");
  expectSame(a, live(1024), "1024");
  expectSame(a, live(333), "333");
}

TEST_F(TempoSync, LoopStartingOnAStepUsesItsTempoFromTheFirstFrame) {
  // Loop region from the step (tick 384, off the 64-frame grid at 95 BPM).
  auto live = [&](int block) {
    MusianEngine* e = make();
    delay(e, 1);
    notes(e, dc(e, 100), {384, 480}, 24);
    song(e, {{0, 95.0, 1}, {384, 60.0, 1}}, 768);
    EXPECT_EQ(musian_set_loop_region(e, 384, 576), 0);
    EXPECT_EQ(musian_seek(e, musian_tick_to_frame(e, 384)), 0);
    musian_play(e);
    auto o = render(e, 250000, block);
    musian_destroy(e);
    return o;
  };
  const auto a = live(64);
  expectSame(a, live(512), "512");
  expectSame(a, live(1000), "1000");
  const auto on = rises(a, 0.05f);
  ASSERT_GE(on.size(), 2u);
  EXPECT_NEAR(on[1] - on[0], 12000, 2);  // 1/16 at 60 BPM, no glide from 95
}

// ---- An export does not depend on what played before.

namespace {
// Every device, mixer strip and automation target away from its default; the
// automations start late, so what comes before must be the knob values.
void kitchen(MusianEngine* e, int sampler, int synth) {
  auto ok = [](int r) { EXPECT_GE(r, 0); };
  ok(musian_route_channel(e, sampler, 1));
  ok(musian_route_channel(e, synth, 2));
  for (int i = 1; i <= 2; ++i) {
    ok(musian_set_insert_volume(e, i, 0.6f));
    ok(musian_set_insert_pan(e, i, 0.3f));
    ok(musian_set_insert_stereo_sep(e, i, -0.4f));
    ok(musian_set_insert_eq(e, i, 0, 120.f, 5.f));
    ok(musian_set_insert_eq(e, i, 2, 6000.f, -4.f));
    const int types[2] = {i == 1 ? 1 : 4, i == 1 ? 3 : 6};  // filter + reverb, compressor + distortion
    for (int s = 0; s < 2; ++s) {
      ok(musian_fx_set(e, i, s, types[s]));
      for (int k = 0; k < musian_fx_param_count(types[s]); ++k) ok(musian_fx_param(e, i, s, k, 0.37f));
    }
    ok(musian_fx_mix(e, i, 1, 0.5f));
  }
  ok(musian_fx_set(e, 3, 0, 5));  // limiter
  ok(musian_set_insert_swap(e, 2, 1));
  ok(musian_mixer_send(e, 1, 3, 0.5f, 0));
  ok(musian_mixer_send(e, 1, 2, 1.f, 1));
  musian_set_master_volume(e, 0.8f);
  // Random arp with echoes on the synth.
  ok(musian_channel_misc_param(e, synth, 7, 5.f));
  ok(musian_channel_misc_param(e, synth, 8, 1.5f));
  ok(musian_channel_misc_param(e, synth, 10, 2.f));
  ok(musian_channel_misc_param(e, synth, 13, 2.f));
  ok(musian_synth_param(e, synth, sp::kFilterCutoff, 0.6f));
  const int t[][4] = {{0, sampler, 0, 0}, {1, sampler, 0, 0}, {2, sampler, 0, 0},      {3, 1, 0, 0}, {4, 1, 0, 0},
                      {5, 1, 0, 1},       {5, 2, 1, 0},       {6, synth, sp::kFilterCutoff, 0},
                      {6, synth, sp::kOsc1Wave + 1, 0},       {7, 0, 0, 0},            {8, sampler, 0, 0}, {11, synth, 0, 0}};
  for (const auto& a : t) {
    const int id = musian_automation_create(e, a[0], a[1], a[2], a[3]);
    ASSERT_GT(id, 0) << a[0];
    const float ticks[2] = {0, 150}, v[2] = {0.2f, 0.9f}, tens[2] = {0, 0};
    const int types[2] = {0, 0};
    ok(musian_automation_set_points(e, id, ticks, v, tens, types, 2));
    const int64_t at = musian_tick_to_frame(e, 240);
    ok(musian_add_automation_clip(e, musian_add_track(e), id, at, musian_tick_to_frame(e, 420) - at, 0));
  }
}
}  // namespace

TEST_F(TempoSync, ExportAfterLivePlaybackEqualsAFreshEngineExport) {
  const Map none;
  for (const Map& map : {none, kRampMap})
    for (const bool pat : {false, true})
      for (const bool what : {false, true}) {  // synced devices; all + mixer, NoteFx, automation
        SCOPED_TRACE(testing::Message() << map.size() << " pat " << pat << " what " << what);
        auto build = [&] {
          MusianEngine* e = make();
          everything(e);
          song(e, map, 768);
          if (what) {
            const int a = dc(e, 40000), b = lfoSynth(e);
            notes(e, a, {0, 200, 400}, 90);
            notes(e, b, {0, 220, 390}, 150);
            kitchen(e, a, b);
          }
          if (pat) musian_set_song_mode(e, 0);
          return e;
        };
        const int range = pat ? 1 : 0;
        MusianEngine* e = build();
        const auto fresh = exportWav(e, range);
        musian_play(e);
        render(e, 150000, 500);
        expectSame(fresh, exportWav(e, range), "while playing");
        render(e, 40000, 500);
        musian_stop(e);
        render(e, 1000, 333);
        expectSame(fresh, exportWav(e, range), "stopped");
        musian_destroy(e);
        if (HasFatalFailure()) return;
      }
}

TEST_F(TempoSync, LivePlaybackResumesAfterAnExport) {
  // Automated values stand past the automation's end; the export (which runs
  // from the knob values) hands them back, and a knob moved since wins.
  const int ch = dc(e_, 8 * kRate);
  notes(e_, ch, {0}, 960);
  ASSERT_EQ(musian_set_insert_volume(e_, 0, 1.f), 0);
  song(e_, {}, 960);
  const int id = musian_automation_create(e_, 3, 0, 0, 0);
  const float ticks[2] = {0, 96}, v[2] = {0.2f, 0.2f}, tens[2] = {0, 0};
  const int types[2] = {0, 0};
  ASSERT_EQ(musian_automation_set_points(e_, id, ticks, v, tens, types, 2), 0);
  ASSERT_GT(musian_add_automation_clip(e_, musian_add_track(e_), id, 24000, 24000, 0), 0);
  musian_play(e_);
  const auto live = render(e_, 60000);
  const float full = std::fabs(live[2 * 20000]), quiet = std::fabs(live[2 * 59000]);
  EXPECT_NEAR(quiet, full * 0.25f, 0.01f);
  EXPECT_FLOAT_EQ(std::fabs(exportWav(e_, 0)[2 * 20000]), full);
  EXPECT_EQ(musian_position(e_), 60000);
  // The held note was cut by the export: hear the song's place with another.
  const auto heard = [&] {
    EXPECT_EQ(musian_preview_channel(e_, ch), 0);
    return std::fabs(render(e_, 4000)[2 * 3900]);
  };
  EXPECT_FLOAT_EQ(heard(), quiet);
  ASSERT_EQ(musian_set_insert_volume(e_, 0, 0.5f), 0);
  exportWav(e_, 0);
  EXPECT_FLOAT_EQ(heard(), full * 0.5f);
  // Back to the start, before the clip: the knob, whatever was exported.
  musian_stop(e_);
  render(e_, 8000);
  musian_play(e_);
  EXPECT_FLOAT_EQ(std::fabs(render(e_, 20000)[2 * 19000]), full * 0.5f);
}

TEST_F(TempoSync, TheExportTailKeepsTheEndTempo) {
  delay(e_, 0, 0.8f);  // 1/32: gaps shorter than the 200 ms that end the tail
  notes(e_, dc(e_, 100), {744}, 24);
  song(e_, kStepMap, 768);  // the note at 276000, the end at 288000, 60 BPM
  const auto on = rises(exportWav(e_, 0, 0), 0.05f);
  ASSERT_GE(on.size(), 7u);
  EXPECT_GT(on[6], 288000 + 20000);
  for (size_t i = 1; i < 7; ++i) EXPECT_NEAR(on[i] - on[i - 1], 6000, 6) << i;
}

TEST_F(TempoSync, StoppedDevicesHoldTheLastTempoUntilMapEditOrPlay) {
  enum { kNothing, kSeek, kMap, kPlayStop };
  for (const int then : {kNothing, kSeek, kMap, kPlayStop}) {
    MusianEngine* e = make();
    delay(e, 5);
    const int ch = dc(e, 100);
    song(e, kStepMap, 768);
    musian_seek(e, 150000);  // 60 BPM zone
    musian_play(e);
    render(e, 48000);
    musian_stop(e);  // back to frame 0, where the map says 120
    render(e, 48000);
    if (then == kSeek) musian_seek(e, 0);  // the app's Stop button: stop + seek
    if (then == kMap) {
      const Map m = {{0, 120.0, 1}, {480, 60.0, 1}};
      ASSERT_EQ(musian_set_tempo_map(e, m.data(), 2), 0);
    }
    if (then == kPlayStop) {
      musian_play(e);
      render(e, 4800);
      musian_stop(e);
    }
    render(e, 96000);
    ASSERT_GE(musian_preview_channel(e, ch), 0);
    const auto on = rises(render(e, 96000), 0.05f);
    ASSERT_EQ(on.size(), 2u) << then;
    EXPECT_NEAR(on[1] - on[0], then == kNothing || then == kSeek ? 48000 : 24000, 6) << then;
    musian_destroy(e);
  }
}

TEST_F(TempoSync, ExportsStartWithSettledRamps) {
  // One sample channel per setting, a constant 0.5 from frame 0: the export's
  // first frame already has the final level.
  auto first = [&](const std::function<void(MusianEngine*, int)>& setup) {
    std::vector<std::vector<float>> o;
    for (const bool played : {false, true}) {
      MusianEngine* e = make();
      const int ch = dc(e, 40000);
      notes(e, ch, {0}, 90);
      EXPECT_EQ(musian_route_channel(e, ch, 1), 0);
      setup(e, ch);
      if (played) {
        musian_play(e);
        render(e, 5000);
      }
      o.push_back(exportWav(e, 1));
      musian_destroy(e);
    }
    expectSame(o[0], o[1], "after live");
    return o[0];
  };
  auto level = [](const std::vector<float>& o, float want, const char* what) {
    for (const size_t f : {size_t{0}, size_t{100}, size_t{10000}}) {
      EXPECT_NEAR(o[2 * f], want, 1e-6) << what << " " << f;
      EXPECT_NEAR(o[2 * f + 1], want, 1e-6) << what << " " << f;
    }
  };
  const float full = first([](MusianEngine*, int) {})[2 * 10000];
  ASSERT_GT(full, 0.1f);
  level(first([](MusianEngine* e, int) { musian_set_insert_mute(e, 1, 1); }), 0.f, "mute");
  level(first([](MusianEngine* e, int) { musian_set_insert_solo(e, 2, 1); }), 0.f, "solo");
  level(first([](MusianEngine* e, int) { musian_mixer_to_master(e, 1, 0); }), 0.f, "no master link");
  level(first([](MusianEngine* e, int) { musian_set_insert_volume(e, 1, 0.25f); }), full * 0.25f, "volume");
  level(first([](MusianEngine* e, int) { musian_set_insert_phase_invert(e, 1, 1); }), -full, "phase");
  level(first([](MusianEngine* e, int) { musian_mixer_send(e, 1, 2, 0.5f, 0); }), full * 1.5f, "send");
  level(first([](MusianEngine* e, int) {
          musian_fx_set(e, 1, 0, 2);
          musian_fx_slots_enable(e, 1, 0);
        }),
        full, "slots off");
  // Muted: silence, not just quiet.
  for (float x : first([](MusianEngine* e, int) { musian_set_insert_mute(e, 1, 1); })) ASSERT_EQ(x, 0.f);
  // Synth: a silenced oscillator set never sounds.
  MusianEngine* e = make();
  const int syn = musian_add_synth_channel(e);
  for (int o = 0; o < 3; ++o) ASSERT_EQ(musian_synth_param(e, syn, sp::kOsc1Level + o * sp::kOscStride, 0.f), 0);
  notes(e, syn, {0}, 90);
  float pk = 0;
  for (float x : exportWav(e, 1)) pk = std::max(pk, std::fabs(x));
  EXPECT_EQ(pk, 0.f);
  musian_destroy(e);
}

TEST_F(TempoSync, ExportsOfTheNewerEffectsDoNotDependOnLivePlayback) {
  // Ids 7-16, each one mixed with its dry signal: LFO phases, envelopes, noise
  // seeds, crossovers and the aligned dry path all start over, settled.
  for (int id = 7; id <= 16; ++id) {
    SCOPED_TRACE(id);
    const int count = musian_fx_param_count(id);
    ASSERT_GT(count, 0);
    auto value = [](int k, bool final) { return static_cast<float>(std::fmod((final ? 0.9 : 0.35) + 0.43 * k, 1.0)); };
    auto build = [&](bool final) {
      MusianEngine* e = make();
      const int a = dc(e, 20000), b = lfoSynth(e);
      notes(e, a, {0, 200}, 90);
      notes(e, b, {0, 220}, 150);
      song(e, {}, 384);
      for (const int ch : {a, b}) EXPECT_EQ(musian_route_channel(e, ch, 1), 0);
      EXPECT_EQ(musian_fx_set(e, 1, 0, id), 0);
      for (int k = 0; k < count; ++k) EXPECT_EQ(musian_fx_param(e, 1, 0, k, value(k, final)), 0);
      EXPECT_EQ(musian_fx_mix(e, 1, 0, final ? 0.5f : 0.f), 0);
      const int au = musian_automation_create(e, 5, 1, 0, 1);  // starts late: knob value before it
      EXPECT_GT(au, 0);
      const float ticks[2] = {0, 90}, v[2] = {0.2f, 0.8f}, tens[2] = {0, 0};
      const int types[2] = {0, 0};
      EXPECT_EQ(musian_automation_set_points(e, au, ticks, v, tens, types, 2), 0);
      EXPECT_GT(musian_add_automation_clip(e, musian_add_track(e), au, musian_tick_to_frame(e, 240),
                                           musian_tick_to_frame(e, 96), 0),
                0);
      return e;
    };
    MusianEngine* e = build(true);
    const auto fresh = exportWav(e, 0);
    musian_destroy(e);
    float pk = 0;
    for (const float x : fresh) {
      ASSERT_TRUE(std::isfinite(x));
      pk = std::max(pk, std::fabs(x));
    }
    EXPECT_GT(pk, 0.001f);
    // Another engine plays other settings past the automation; the final ones
    // arrive just before the export, so every glide is still under way.
    e = build(false);
    musian_play(e);
    render(e, 90000, 500);
    for (int k = 0; k < count; ++k) ASSERT_EQ(musian_fx_param(e, 1, 0, k, value(k, true)), 0);
    ASSERT_EQ(musian_fx_mix(e, 1, 0, 0.5f), 0);
    render(e, 100, 100);
    expectSame(fresh, exportWav(e, 0), "gliding");
    render(e, 30000, 333);
    expectSame(fresh, exportWav(e, 0), "while playing");
    musian_destroy(e);
    if (HasFatalFailure()) return;
  }
}

TEST_F(TempoSync, TheExportTailWaitsForDueEchoes) {
  // 120 -> 60 BPM, 1/4 echoes a second apart: far more than the 200 ms of
  // silence that otherwise end the tail (at 288000).
  struct Case {
    const char* what;
    float feedback;
    std::function<void(MusianEngine*)> setup;
    std::vector<int> echoes;  // expected onsets from 288000 on
  };
  const auto none = [](MusianEngine*) {};
  const Case cases[] = {
      {"one echo", 0.f, none, {288000}},
      {"no mix", 0.8f, [](MusianEngine* e) { musian_fx_mix(e, 0, 0, 0.f); }, {}},
      {"slot off", 0.8f, [](MusianEngine* e) { musian_fx_enable(e, 0, 0, 0); }, {}},
      {"slots off", 0.8f, [](MusianEngine* e) { musian_fx_slots_enable(e, 0, 0); }, {}},
  };
  for (const Case& c : cases) {
    SCOPED_TRACE(c.what);
    MusianEngine* e = make();
    delay(e, 5, c.feedback);
    c.setup(e);
    notes(e, dc(e, 3000), {672}, 24);  // at 240000
    song(e, kStepMap, 768);
    const auto o = exportWav(e, 0, 0);
    std::vector<int> on;
    for (int f : rises(o, 0.03f))
      if (f > 250000) on.push_back(f);
    ASSERT_EQ(on.size(), c.echoes.size());
    for (size_t i = 0; i < on.size(); ++i) EXPECT_NEAR(on[i], c.echoes[i], 6);
    // Ends 200 ms after the last sound: nothing else is due.
    EXPECT_NEAR(static_cast<double>(o.size() / 2), 288000 + 9600 + (on.empty() ? 0 : 3000), 100);
    musian_destroy(e);
  }
  // The coordinates of the original report: feedback, notes at 0 and 672.
  delay(e_, 5, 0.8f);
  notes(e_, dc(e_, 3000), {0, 672}, 24);
  song(e_, kStepMap, 768);
  const auto o = exportWav(e_, 0, 0);
  const auto on = rises(o, 0.03f);  // the first note's echoes sound in between
  for (int i = 0; i < 4; ++i)  // the float glide settles up to 5 samples short per lap
    EXPECT_TRUE(std::any_of(on.begin(), on.end(), [&](int f) { return std::abs(f - 288000 - 48000 * i) <= 24; })) << i;
  EXPECT_LE(o.size() / 2, 288000u + 10u * kRate);  // the longest tail
}

TEST_F(TempoSync, TheExportTailWaitsForDueNoteEchoes) {
  // Channel echoes (Misc) a beat apart; muted or silent ones do not count.
  for (const int silent : {0, 1, 2}) {
    MusianEngine* e = make();
    const int ch = dc(e, 3000);
    notes(e, ch, {672}, 24);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 13, 3.f), 0);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 14, 4.f), 0);
    if (silent == 1) musian_set_channel_mute(e, ch, 1);
    if (silent == 2) musian_channel_misc_param(e, ch, 15, 0.f);
    song(e, kStepMap, 768);
    const auto o = exportWav(e, 0, 0);
    const auto on = rises(o, 0.03f);
    if (silent) {
      EXPECT_EQ(on.size(), silent == 1 ? 0u : 1u);
      EXPECT_NEAR(static_cast<double>(o.size() / 2), 288000 + 9600, 100) << silent;
    } else {
      ASSERT_EQ(on.size(), 4u);
      EXPECT_NEAR(on[3], 240000 + 3 * 48000, 6);
      EXPECT_NEAR(static_cast<double>(o.size() / 2), 384000 + 3000 + 9600, 200);
    }
    musian_destroy(e);
  }
}

TEST_F(TempoSync, TheExportTailWaitsForWhatEffectsHoldBack) {
  // Sounds that come late without being a Delay echo, or one that a second
  // effect holds back a little longer.
  struct Case {
    const char* what;
    std::function<void(MusianEngine*)> setup;
    int note;   // tick
    int from;   // the late sound starts in from..to
    int to;
  };
  const Case cases[] = {
      {"reverb pre-delay",
       [](MusianEngine* e) {
         musian_fx_set(e, 0, 0, 3);
         musian_fx_param(e, 0, 0, 2, 1.f);
       },
       766, 287500 + 10700, 287500 + 14400},
      {"echo through a wet chorus",
       [](MusianEngine* e) {
         delay(e, 5);
         musian_fx_set(e, 0, 1, 11);
         musian_fx_param(e, 0, 1, 1, 0.f);  // depth
         musian_fx_param(e, 0, 1, 2, 1.f);  // 40 ms
         musian_fx_param(e, 0, 1, 5, 1.f);  // wet only
       },
       720, 312000 + 1500, 312000 + 2600},
  };
  for (const Case& c : cases) {
    SCOPED_TRACE(c.what);
    MusianEngine* e = make();
    c.setup(e);
    notes(e, dc(e, 300), {c.note}, 6);
    song(e, kStepMap, 768);
    const auto o = exportWav(e, 0, 0);
    bool late = false;
    for (int f : rises(o, 1e-3f)) late = late || (f >= c.from && f <= c.to);
    EXPECT_TRUE(late) << o.size() / 2;
    musian_destroy(e);
  }
}

TEST_F(TempoSync, ExportSeesEveryEditWithoutAnythingRendering) {
  // More edits than the publish queue holds: the export takes the last one.
  const int ch = dc(e_, 1000);
  song(e_, {}, 768);
  for (int i = 0; i < 200; ++i) notes(e_, ch, {i * 3}, 24);
  const int t = musian_add_track(e_);
  int clip = 0;
  for (int i = 0; i < 200; ++i) {
    if (clip) musian_remove_clip(e_, clip);
    clip = musian_add_pattern_clip(e_, t, 1, 192000 + i * 100, 1000, 0);
    ASSERT_GT(clip, 0);
  }
  const auto o = exportWav(e_, 0);
  EXPECT_EQ(o.size() / 2, 192000u + 19900u + 1000u);
  EXPECT_EQ(rises(o, 0.05f), (std::vector<int>{597 * 250}));
}

TEST_F(TempoSync, TheExportTailKeepsLateSoundingEchoes) {
  // The last channel echo starts silently: leading silence in the sample, or a
  // synth's envelope delay / slow attack. Various phases inside a block.
  for (const int lead : {0, 1200, 12000})
    for (const int note : {672, 684, 690}) {
      SCOPED_TRACE(testing::Message() << "lead " << lead << " note " << note);
      MusianEngine* e = make();
      const int ch = musian_add_channel(
          e, wav("lead" + std::to_string(lead) + ".wav", lead + 3000, [&](int i) { return i < lead ? 0.f : 0.5f; }).c_str());
      notes(e, ch, {note}, 96);
      ASSERT_EQ(musian_channel_misc_param(e, ch, 13, 2.f), 0);
      ASSERT_EQ(musian_channel_misc_param(e, ch, 14, 4.f), 0);
      ASSERT_EQ(musian_channel_misc_param(e, ch, 15, 0.8f), 0);
      ASSERT_EQ(musian_fx_set(e, 0, 0, 5), 0);  // limiter: 1 ms late
      song(e, {}, 768);
      const auto o = exportWav(e, 0, 0);
      const auto on = rises(o, 0.05f);
      ASSERT_EQ(on.size(), 3u);
      const int last = note * 250 + lead + 48000;
      EXPECT_NEAR(on[2], last, 60);
      EXPECT_NEAR(static_cast<double>(o.size() / 2), std::max(last + 3000, 192000) + 9600, 700);
      musian_destroy(e);
    }
  for (const int slow : {sp::kAmpDelay, sp::kAmpAttack}) {
    SCOPED_TRACE(slow);
    MusianEngine* e = make();
    const int ch = musian_add_synth_channel(e);
    ASSERT_EQ(musian_synth_param(e, ch, slow, 0.55f), 0);
    notes(e, ch, {700}, 400);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 13, 1.f), 0);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 14, 8.f), 0);
    song(e, {}, 768);
    const auto o = exportWav(e, 0, 0);
    // The echo (at 223000, 17000 long) rises for longer than 200 ms.
    EXPECT_GT(o.size() / 2, 223000u + 17000u + 9600u);
    float pk = 0;
    for (size_t i = 2 * 223000; i < o.size(); ++i) pk = std::max(pk, std::fabs(o[i]));
    EXPECT_GT(pk, 0.02f);
    musian_destroy(e);
  }
}

TEST_F(TempoSync, TheExportTailIgnoresWhatCannotBeHeard) {
  // Channel echoes and a long silent-ending sample behind every kind of closed door.
  using Setup = std::function<void(MusianEngine*, int)>;
  const std::vector<std::pair<const char*, Setup>> doors = {
      {"channel mute", [](MusianEngine* e, int ch) { musian_set_channel_mute(e, ch, 1); }},
      {"channel volume", [](MusianEngine* e, int ch) { musian_set_channel_volume(e, ch, 0.f); }},
      {"insert mute", [](MusianEngine* e, int) { musian_set_insert_mute(e, 1, 1); }},
      {"insert volume", [](MusianEngine* e, int) { musian_set_insert_volume(e, 1, 0.f); }},
      {"other insert solo", [](MusianEngine* e, int) { musian_set_insert_solo(e, 2, 1); }},
      {"no route", [](MusianEngine* e, int) { musian_mixer_to_master(e, 1, 0); }},
      {"muted bus", [](MusianEngine* e, int) {
         musian_mixer_to_master(e, 1, 0);
         musian_mixer_send(e, 1, 2, 1.f, 0);
         musian_set_insert_mute(e, 2, 1);
       }},
      {"sidechain only", [](MusianEngine* e, int) {
         musian_mixer_to_master(e, 1, 0);
         musian_mixer_send(e, 1, 2, 1.f, 1);
       }},
      {"master mute", [](MusianEngine* e, int) { musian_set_insert_mute(e, 0, 1); }},
      {"open", [](MusianEngine*, int) {}},
      {"open bus", [](MusianEngine* e, int) {
         musian_mixer_to_master(e, 1, 0);
         musian_mixer_send(e, 1, 2, 1.f, 0);
       }},
  };
  for (const auto& [name, setup] : doors) {
    SCOPED_TRACE(name);
    MusianEngine* e = make();
    const int ch = dc(e, 30000);
    notes(e, ch, {700}, 24);
    musian_route_channel(e, ch, 1);
    musian_channel_misc_param(e, ch, 13, 2.f);
    musian_channel_misc_param(e, ch, 14, 8.f);
    ASSERT_EQ(musian_fx_set(e, 1, 0, 2), 0);  // a Delay behind the same door
    setup(e, ch);
    song(e, {}, 768);
    const auto n = exportWav(e, 0, 0).size() / 2;
    if (std::string(name).starts_with("open")) EXPECT_GT(n, 175000u + 96000u);
    else EXPECT_NEAR(static_cast<double>(n), 192000 + 9600, 100);
    musian_destroy(e);
  }
}

TEST_F(TempoSync, TheExportTailIgnoresAPreDelayNobodyHears) {
  using Setup = std::function<void(MusianEngine*)>;
  const std::vector<std::pair<const char*, Setup>> doors = {
      {"insert mute", [](MusianEngine* e) { musian_set_insert_mute(e, 1, 1); }},
      {"insert volume", [](MusianEngine* e) { musian_set_insert_volume(e, 1, 0.f); }},
      {"other insert solo", [](MusianEngine* e) { musian_set_insert_solo(e, 2, 1); }},
      {"no route", [](MusianEngine* e) { musian_mixer_to_master(e, 1, 0); }},
      {"master mute", [](MusianEngine* e) { musian_set_insert_mute(e, 0, 1); }},
      {"open", [](MusianEngine*) {}},
  };
  for (const auto& [what, setup] : doors) {
    SCOPED_TRACE(what);
    MusianEngine* e = make();
    const int ch = dc(e, 300);
    ASSERT_EQ(musian_route_channel(e, ch, 1), 0);
    musian_fx_set(e, 1, 0, 3);
    musian_fx_param(e, 1, 0, 2, 1.f);
    setup(e);
    notes(e, ch, {766}, 6);  // the last 2 ticks of the song
    song(e, kStepMap, 768);
    const size_t frames = exportWav(e, 0, 0).size() / 2;
    if (std::string(what) == "open") EXPECT_GT(frames, 288000u + 20000u);
    else EXPECT_EQ(frames, 288000u + 9600u);
    musian_destroy(e);
  }
}

TEST_F(TempoSync, TheExportTailKeepsTheEndOfAnEchoInsideAChorus) {
  // Each echo is silence, then a click as the sample ends, 40 ms later out of a
  // wet chorus. Various phases inside a block.
  for (int lead = 15000; lead < 17000; lead += 500) {
    SCOPED_TRACE(lead);
    MusianEngine* e = make();
    const int ch = musian_add_channel(
        e, wav("late" + std::to_string(lead) + ".wav", lead + 50, [&](int i) { return i < lead ? 0.f : 0.5f; }).c_str());
    musian_fx_set(e, 0, 0, 11);
    musian_fx_param(e, 0, 0, 1, 0.f);
    musian_fx_param(e, 0, 0, 2, 1.f);
    musian_fx_param(e, 0, 0, 5, 1.f);
    notes(e, ch, {690}, 96);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 13, 2.f), 0);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 14, 4.f), 0);
    ASSERT_EQ(musian_channel_misc_param(e, ch, 15, 0.8f), 0);
    song(e, {}, 768);
    const auto on = rises(exportWav(e, 0, 0), 1e-3f);
    ASSERT_FALSE(on.empty());
    EXPECT_GT(on.back(), 690 * 250 + 48000 + lead + 1500);  // the last echo, past the range
    musian_destroy(e);
  }
}

TEST_F(TempoSync, TheExportTailEndsWhenADitheredReverbFades) {
  size_t frames[2];
  for (const int dither : {0, 1}) {
    MusianEngine* e = make();
    musian_fx_set(e, 0, 0, 3);
    musian_fx_set(e, 0, 1, 15);
    musian_fx_param(e, 0, 1, 2, static_cast<float>(dither));
    notes(e, dc(e, 3000), {0}, 24);
    song(e, {}, 384);
    frames[dither] = exportWav(e, 0, 0).size() / 2;
    musian_destroy(e);
  }
  // The crusher alone cuts the reverb at half a step; the dither carries it on
  // down to -90 dBFS, not to the 10 s limit.
  EXPECT_GE(frames[1], frames[0]);
  EXPECT_LT(frames[1], 96000u + 5u * kRate);
}
