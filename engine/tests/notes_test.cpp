#include <gtest/gtest.h>

#include <cmath>
#include <filesystem>
#include <functional>
#include <random>
#include <string>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

struct N {
  int32_t start, len;
  uint8_t pitch;
  float vel;
  uint8_t muted;
};

class NotesTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_notes_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
    ASSERT_EQ(musian_set_bpm(eng_, 120.0), 0);
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  int channel(int64_t frames, const std::function<float(int64_t)>& f, const std::string& name) {
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i) data[i * 2] = data[i * 2 + 1] = f(i);
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav wav;
    EXPECT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&wav, static_cast<drwav_uint64>(frames), data.data());
    drwav_uninit(&wav);
    const int ch = musian_add_channel(eng_, path.c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  int dc(int64_t frames = kRate, float v = 0.5f) {
    return channel(frames, [v](int64_t) { return v; }, "dc.wav");
  }
  int setNotes(int ch, const std::vector<N>& ns) {
    std::vector<int32_t> s, l;
    std::vector<uint8_t> p, m;
    std::vector<float> v;
    for (const N& n : ns) {
      s.push_back(n.start);
      l.push_back(n.len);
      p.push_back(n.pitch);
      v.push_back(n.vel);
      m.push_back(n.muted);
    }
    return musian_set_channel_notes(eng_, ch, s.data(), l.data(), p.data(), v.data(), m.data(),
                                    static_cast<int>(ns.size()));
  }
  std::vector<float> render(int64_t frames, int block = 509) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    for (int64_t f = 0; f < frames; f += block) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - f));
      musian_render_offline(eng_, out.data() + f * 2, n);
    }
    return out;
  }
  static std::vector<int64_t> onsets(const std::vector<float>& out) {
    std::vector<int64_t> r;
    const int64_t n = static_cast<int64_t>(out.size() / 2);
    for (int64_t f = 0; f < n; ++f)
      if (out[f * 2] != 0.f && (f == 0 || out[(f - 1) * 2] == 0.f)) r.push_back(f);
    return r;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

// 120 BPM, 48 kHz: 1 beat = 96 ticks = 24000 frames.
TEST_F(NotesTest, NoteTriggersAtTick) {
  const int ch = dc(1000);
  ASSERT_EQ(setNotes(ch, {{96, 24, 72, 1.f, 0}}), 0);
  musian_play(eng_);
  const auto on = onsets(render(30000));
  ASSERT_EQ(on.size(), 1u);
  EXPECT_NEAR(static_cast<double>(on[0]), 24000.0, 1.0);
}

TEST_F(NotesTest, PitchOctaveUpHalvesPeriod) {
  const int ch = channel(kRate, [](int64_t i) { return 0.5f * static_cast<float>(std::sin(2 * kPi * 441.0 * i / kRate)); },
                         "sine.wav");
  ASSERT_EQ(setNotes(ch, {{0, 96, 84, 1.f, 0}}), 0);  // root 72 (C5) + octave
  musian_play(eng_);
  const auto out = render(12000);
  // Count rising zero crossings in frames [1000, 11000) -> frequency.
  int crossings = 0;
  for (int f = 1000; f < 11000; ++f)
    if (out[(f - 1) * 2] < 0.f && out[f * 2] >= 0.f) ++crossings;
  const double hz = crossings / (10000.0 / kRate);
  EXPECT_NEAR(hz, 882.0, 882.0 * 0.02);
}

TEST_F(NotesTest, NoteOffReleases) {
  const int ch = dc(kRate);
  ASSERT_EQ(setNotes(ch, {{0, 24, 72, 1.f, 0}}), 0);  // 24 ticks = 6000 frames
  musian_play(eng_);
  const auto out = render(12000);
  EXPECT_GT(std::fabs(out[5000 * 2]), 0.1f);
  const float lim = 0.39f * 0.001f;  // -60 dB of the sustained level
  for (int f = 6000 + 480; f < 12000; ++f) ASSERT_LE(std::fabs(out[f * 2]), lim) << f;
}

TEST_F(NotesTest, MutedNoteSilent) {
  const int ch = dc(1000);
  ASSERT_EQ(setNotes(ch, {{0, 24, 72, 1.f, 1}}), 0);
  musian_play(eng_);
  for (float s : render(8000)) ASSERT_EQ(s, 0.f);
}

TEST_F(NotesTest, VelocityScalesGain) {
  const int ch = dc(kRate);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f, 0}}), 0);
  musian_play(eng_);
  const float full = render(2000)[1000 * 2];
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 0.5f, 0}}), 0);
  ASSERT_EQ(musian_seek(eng_, 0), 0);
  musian_play(eng_);
  const float half = render(2000)[1000 * 2];
  ASSERT_GT(full, 0.f);
  EXPECT_NEAR(half / full, 0.5f, 0.005f);
}

TEST_F(NotesTest, ExtremePitchSafe) {
  const int ch = dc(1000);
  ASSERT_EQ(setNotes(ch, {{0, 384, 0, 1.f, 0}, {0, 384, 127, 1.f, 0}}), 0);
  musian_play(eng_);
  const auto out = render(48000);
  // Pitch 127 (ratio ~24) ends after ~42 frames; pitch 0 (ratio 1/64) lasts the whole note.
  for (float s : out) ASSERT_TRUE(std::isfinite(s));
  EXPECT_GT(std::fabs(out[47000 * 2]), 0.1f);
}

TEST_F(NotesTest, ShortNoteAtWrap) {
  ASSERT_EQ(musian_set_pattern_length(eng_, 4), 0);  // 96 ticks = 24000 frames
  const int ch = dc(kRate);
  ASSERT_EQ(setNotes(ch, {{95, 1, 72, 1.f, 0}}), 0);
  musian_play(eng_);
  const auto out = render(24000 + 2000, 257);
  const auto on = onsets(out);
  ASSERT_EQ(on.size(), 1u);
  EXPECT_NEAR(static_cast<double>(on[0]), 23750.0, 1.0);
  // Released 250 frames later, silent within 10 ms.
  for (int f = 24000 + 480; f < 26000; ++f) ASSERT_EQ(out[f * 2], 0.f) << f;
}

TEST_F(NotesTest, StepsAndNotesCoexist) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(setNotes(ch, {{48, 24, 72, 1.f, 0}}), 0);  // tick 48 = 12000 frames
  musian_play(eng_);
  const auto on = onsets(render(20000));
  ASSERT_EQ(on.size(), 2u);
  EXPECT_NEAR(static_cast<double>(on[0]), 0.0, 1.0);
  EXPECT_NEAR(static_cast<double>(on[1]), 12000.0, 1.0);
}

TEST_F(NotesTest, RejectsInvalidNotes) {
  const int ch = dc(100);
  ASSERT_EQ(setNotes(ch, {{0, 24, 72, 1.f, 0}}), 0);
  EXPECT_EQ(setNotes(ch, {{0, 0, 72, 1.f, 0}}), -1);     // length 0
  EXPECT_EQ(setNotes(ch, {{0, 24, 128, 1.f, 0}}), -1);   // pitch
  EXPECT_EQ(setNotes(ch, {{0, 24, 72, 1.5f, 0}}), -1);   // velocity
  EXPECT_EQ(setNotes(ch, {{0, 24, 72, NAN, 0}}), -1);
  EXPECT_EQ(setNotes(ch, {{-1, 24, 72, 1.f, 0}}), -1);   // start
  EXPECT_EQ(setNotes(ch + 99, {}), -100);
  EXPECT_EQ(musian_set_channel_notes(eng_, ch, nullptr, nullptr, nullptr, nullptr, nullptr, 4097), -1);
  EXPECT_EQ(musian_set_channel_notes(eng_, ch, nullptr, nullptr, nullptr, nullptr, nullptr, 1), -1);
  // Nothing changed: the original note still plays.
  musian_play(eng_);
  EXPECT_EQ(onsets(render(2000)).size(), 1u);
  ASSERT_EQ(setNotes(ch, {}), 0);
}

TEST_F(NotesTest, PreviewNotePlays) {
  const int ch = dc(1000);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 0.5f), 0);  // transport stopped
  const auto out = render(64);
  EXPECT_NEAR(out[0], 0.78f * 0.5f * 0.5f, 1e-4f);
  EXPECT_EQ(musian_preview_note(eng_, ch, 128, 0.5f), -1);
  EXPECT_EQ(musian_preview_note(eng_, ch, 72, 2.f), -1);
  EXPECT_EQ(musian_preview_note(eng_, ch + 99, 72, 0.5f), -100);
}

namespace {
// Rising zero crossings (interpolated) of the left channel in frames [a, b).
double hzOf(const std::vector<float>& out, int64_t a, int64_t b) {
  double first = -1, last = -1;
  int count = 0;
  for (int64_t f = a + 1; f < b; ++f) {
    const float p = out[(f - 1) * 2], q = out[f * 2];
    if (p < 0.f && q >= 0.f) {
      const double t = static_cast<double>(f - 1) + p / (p - q);
      if (first < 0) first = t;
      last = t;
      ++count;
    }
  }
  return count < 2 ? 0.0 : (count - 1) * kRate / (last - first);
}
float peakOf(const std::vector<float>& out, int64_t a, int64_t b) {
  float m = 0;
  for (int64_t f = a; f < b; ++f) m = std::max(m, std::fabs(out[f * 2]));
  return m;
}
}  // namespace

TEST_F(NotesTest, SynthChannelPlaysPianoRollNotes) {
  const int ch = musian_add_synth_channel(eng_);
  ASSERT_GT(ch, 0);
  ASSERT_EQ(musian_synth_param(eng_, ch, 0, 0.f), 0);  // osc1 Seno
  ASSERT_EQ(setNotes(ch, {{0, 96, 60, 1.f, 0}, {192, 96, 84, 1.f, 1}}), 0);  // 2nd muted
  musian_play(eng_);
  const auto out = render(kRate * 2);
  EXPECT_NEAR(hzOf(out, 2400, 21600), 261.63, 0.5);  // C4
  EXPECT_LT(peakOf(out, 24000 + 24000, 24000 * 4), 1e-4f);  // released after 200 ms, muted note silent
}

TEST_F(NotesTest, SynthPreviewNoteSoundsWhileStopped) {
  const int ch = musian_add_synth_channel(eng_);
  ASSERT_GT(ch, 0);
  ASSERT_EQ(musian_synth_param(eng_, ch, 0, 0.f), 0);
  ASSERT_EQ(musian_preview_note(eng_, ch, 81, 1.f), 0);  // A5
  const auto out = render(kRate);
  EXPECT_NEAR(hzOf(out, 1200, 10000), 880.0, 1.0);
  EXPECT_LT(peakOf(out, kRate * 3 / 4, kRate), 1e-4f);  // preview note-off
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);  // C5
  const auto two = render(kRate * 2);
  EXPECT_NEAR(hzOf(two, 1200, 10000), 523.25, 1.0);
}

// ---- Patterns and pattern clips (plan 11). 120 BPM, 48 kHz: step = 6000
// frames, 16-step pattern = 96000 frames (1 bar). Default pattern id = 1.
namespace {
constexpr int64_t kStep = 6000;
constexpr int64_t kBar = 96000;
}  // namespace

TEST_F(NotesTest, DefaultPatternIsOneAndApiValidates) {
  EXPECT_EQ(musian_pattern_select(eng_, 1), 0);
  EXPECT_EQ(musian_pattern_select(eng_, 2), -1);
  EXPECT_EQ(musian_pattern_delete(eng_, 1), -1);  // the last pattern stays
  const int p2 = musian_pattern_create(eng_);
  EXPECT_EQ(p2, 2);
  EXPECT_EQ(musian_pattern_set_length(eng_, p2, 0), -1);
  EXPECT_EQ(musian_pattern_set_length(eng_, p2, 513), -1);
  EXPECT_EQ(musian_pattern_set_length(eng_, 99, 8), -1);
  EXPECT_EQ(musian_pattern_set_length(eng_, p2, 8), 0);
  const int ch = dc(100);
  EXPECT_EQ(musian_set_step_in(eng_, 99, ch, 0, 1), -1);
  EXPECT_EQ(musian_set_step_in(eng_, p2, ch, 8, 1), -1);  // beyond p2's length
  EXPECT_EQ(musian_set_step_in(eng_, p2, 999, 0, 1), -100);
  EXPECT_EQ(musian_set_step_in(eng_, p2, ch, 7, 1), 0);
  const int t = musian_add_track(eng_);
  EXPECT_EQ(musian_add_pattern_clip(eng_, t, 99, 0, kBar, 0), -1);
  EXPECT_EQ(musian_add_pattern_clip(eng_, 999, 1, 0, kBar, 0), -100);
  EXPECT_EQ(musian_add_pattern_clip(eng_, t, 1, -1, kBar, 0), -1);
  EXPECT_EQ(musian_add_pattern_clip(eng_, t, 1, 0, 0, 0), -1);
  EXPECT_EQ(musian_add_pattern_clip(eng_, t, 1, 0, kBar, -1), -1);
  const int c = musian_add_pattern_clip(eng_, t, 1, 0, kBar, 0);
  EXPECT_GT(c, 0);
  EXPECT_EQ(musian_clip_length(eng_, c), kBar);
  EXPECT_EQ(musian_set_clip_region(eng_, c, kBar * 3, kBar * 5), 0);  // any window
  EXPECT_EQ(musian_pattern_delete(eng_, p2), 0);
  EXPECT_EQ(musian_pattern_select(eng_, p2), -1);
}

TEST_F(NotesTest, PatModePlaysOnlySelectedPattern) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);  // current = Pattern 1
  const int p2 = musian_pattern_create(eng_);
  ASSERT_EQ(musian_set_step_in(eng_, p2, ch, 4, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(kBar)), (std::vector<int64_t>{0}));
  musian_stop(eng_);
  ASSERT_EQ(musian_pattern_select(eng_, p2), 0);
  ASSERT_EQ(musian_seek(eng_, 0), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(kBar)), (std::vector<int64_t>{4 * kStep}));
  // Existing setters act on the current pattern.
  ASSERT_EQ(musian_set_step(eng_, ch, 4, 0), 0);
  ASSERT_EQ(musian_pattern_select(eng_, 1), 0);
  musian_stop(eng_);
  ASSERT_EQ(musian_seek(eng_, 0), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(kBar)), (std::vector<int64_t>{0}));
}

TEST_F(NotesTest, SwitchPatternWhilePlayingNoStuckNotes) {
  const int ch = dc(kRate * 4);
  ASSERT_EQ(setNotes(ch, {{0, 192, 72, 1.f, 0}}), 0);  // half a bar in Pattern 1
  const int p2 = musian_pattern_create(eng_);
  musian_play(eng_);
  auto out = render(10000);
  ASSERT_EQ(musian_pattern_select(eng_, p2), 0);  // empty pattern
  auto rest = render(2 * kBar);
  out.insert(out.end(), rest.begin(), rest.end());
  EXPECT_GT(std::fabs(out[20000 * 2]), 0.1f);
  for (int64_t f = kBar / 2 + 480; f < 2 * kBar; ++f) ASSERT_LE(std::fabs(out[f * 2]), 1e-3f) << f;
}

TEST_F(NotesTest, SongPlaysPatternClipsAtExactFrames) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  const int p2 = musian_pattern_create(eng_);
  ASSERT_EQ(musian_set_step_in(eng_, p2, ch, 4, 1), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 0, kBar, 0), 0);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, p2, kBar, kBar, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(3 * kBar)), (std::vector<int64_t>{0, kBar + 4 * kStep}));
}

TEST_F(NotesTest, PatternClipOffsetStartsMidPattern) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 8, 1), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, kStep, kBar, kBar / 2), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(2 * kBar)), (std::vector<int64_t>{kStep, kStep + kBar / 2}));
}

TEST_F(NotesTest, LongPatternClipLoopsPattern) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(musian_pattern_set_length(eng_, 1, 8), 0);  // half a bar
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 0, kBar + 10, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(3 * kBar)), (std::vector<int64_t>{0, kBar / 2, kBar}));
}

TEST_F(NotesTest, PatternClipEndCutsNote) {
  const int ch = dc(kRate * 4);
  ASSERT_EQ(setNotes(ch, {{0, 384, 72, 1.f, 0}}), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 0, 30000, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  const auto out = render(kBar);
  EXPECT_GT(std::fabs(out[29000 * 2]), 0.1f);
  for (int64_t f = 30000 + 480; f < kBar; ++f) ASSERT_LE(std::fabs(out[f * 2]), 1e-3f) << f;
}

TEST_F(NotesTest, MutedPatternClipSilent) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  const int t = musian_add_track(eng_);
  const int c = musian_add_pattern_clip(eng_, t, 1, 0, kBar, 0);
  ASSERT_EQ(musian_set_clip_mute(eng_, c, 1), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_TRUE(onsets(render(kBar)).empty());
}

TEST_F(NotesTest, DeletingPatternRemovesItsClips) {
  const int ch = dc(100);
  const int p2 = musian_pattern_create(eng_);
  ASSERT_EQ(musian_set_step_in(eng_, p2, ch, 0, 1), 0);
  const int t = musian_add_track(eng_);
  const int c = musian_add_pattern_clip(eng_, t, p2, 0, kBar, 0);
  const int keep = musian_add_pattern_clip(eng_, t, 1, kBar, kBar, 0);
  ASSERT_EQ(musian_pattern_delete(eng_, p2), 0);
  EXPECT_EQ(musian_clip_length(eng_, c), -1);
  EXPECT_EQ(musian_clip_length(eng_, keep), kBar);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_TRUE(onsets(render(kBar)).empty());
}

TEST_F(NotesTest, DeletingCurrentPatternSelectsAnother) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  const int p2 = musian_pattern_create(eng_);
  ASSERT_EQ(musian_pattern_select(eng_, p2), 0);
  ASSERT_EQ(musian_pattern_delete(eng_, p2), 0);  // falls back to Pattern 1
  musian_play(eng_);
  EXPECT_EQ(onsets(render(kBar / 2)), (std::vector<int64_t>{0}));
}

TEST_F(NotesTest, SongLoopAcrossPatternClipsNoDoubleOrMissedStep) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 8, 1), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 0, kBar, 0), 0);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, kBar, kBar, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  ASSERT_EQ(musian_set_loop(eng_, kBar / 2, kBar + kBar / 2, 1), 0);
  ASSERT_EQ(musian_seek(eng_, kBar / 2), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(2 * kBar)), (std::vector<int64_t>{0, kBar / 2, kBar, kBar + kBar / 2}));
}

TEST_F(NotesTest, SynthChannelThroughPatternClip) {
  const int ch = musian_add_synth_channel(eng_);
  ASSERT_EQ(musian_synth_param(eng_, ch, 0, 0.f), 0);
  const int p2 = musian_pattern_create(eng_);
  std::vector<int32_t> s{0}, l{96};
  std::vector<uint8_t> p{60}, m{0};
  std::vector<float> v{1.f};
  ASSERT_EQ(musian_set_channel_notes_in(eng_, p2, ch, s.data(), l.data(), p.data(), v.data(), m.data(), 1), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, p2, kBar, kBar, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  const auto out = render(2 * kBar);
  EXPECT_LT(peakOf(out, 0, kBar), 1e-4f);
  EXPECT_NEAR(hzOf(out, kBar + 2400, kBar + 21600), 261.63, 0.5);
}

TEST_F(NotesTest, SwingAppliesInPatternClip) {
  const int ch = dc(100);
  ASSERT_EQ(musian_set_step(eng_, ch, 1, 1), 0);
  ASSERT_EQ(musian_set_swing(eng_, 1.f), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, kBar, kBar, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(2 * kBar)), (std::vector<int64_t>{kBar + kStep + kStep / 2}));
}
