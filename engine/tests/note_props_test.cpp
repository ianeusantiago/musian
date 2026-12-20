// Plan 20: per-note properties (pan, release, Mod X/Y, fine pitch), slide
// and portamento notes, through the C API.
#include <gtest/gtest.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <functional>
#include <random>
#include <string>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"
#include "synth/synth_params.h"

namespace fs = std::filesystem;
namespace sp = musian::synth;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;
constexpr float kVol = 0.78f;

MusianNoteEx note(int32_t start, int32_t len, uint8_t pitch, float vel = 1.f) {
  MusianNoteEx n{};
  n.size = sizeof(MusianNoteEx);
  n.version = MUSIAN_NOTE_EX_VERSION;
  n.start_ticks = start;
  n.length_ticks = len;
  n.pitch = pitch;
  n.velocity = vel;
  n.release = 0.5f;
  return n;
}
MusianNoteEx slideNote(int32_t start, int32_t len, uint8_t pitch, uint8_t color = 0) {
  MusianNoteEx n = note(start, len, pitch);
  n.slide = 1;
  n.color = color;
  return n;
}
MusianNoteEx portaNote(int32_t start, int32_t len, uint8_t pitch) {
  MusianNoteEx n = note(start, len, pitch);
  n.porta = 1;
  return n;
}

class NoteProps : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_noteprops_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
            std::to_string(std::random_device{}()));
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
  static constexpr int64_t kRampLen = 400000;
  int ramp(const std::string& name = "ramp.wav") {
    return channel(kRampLen, [](int64_t i) { return static_cast<float>(i) / static_cast<float>(kRampLen); }, name);
  }
  int dc(int64_t frames = kRate, float v = 0.5f, const std::string& name = "dc.wav") {
    return channel(frames, [v](int64_t) { return v; }, name);
  }
  int sine(double hz, const std::string& name) {
    return channel(kRate, [hz](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * hz * i / kRate)); },
                   name);
  }
  int synth() {
    const int s = musian_add_synth_channel(eng_);
    EXPECT_GT(s, 0);
    return s;
  }
  int setEx(int ch, const std::vector<MusianNoteEx>& ns) {
    return musian_set_channel_notes_ex(eng_, ch, ns.data(), static_cast<int>(ns.size()));
  }
  int setOld(int ch, const std::vector<MusianNoteEx>& ns) {
    std::vector<int32_t> s, l;
    std::vector<uint8_t> p, m;
    std::vector<float> v;
    for (const auto& n : ns) {
      s.push_back(n.start_ticks);
      l.push_back(n.length_ticks);
      p.push_back(n.pitch);
      v.push_back(n.velocity);
      m.push_back(0);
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
  static uint64_t hash(const std::vector<float>& v) {
    uint64_t h = 1469598103934665603ull;
    for (float x : v) {
      uint32_t b;
      std::memcpy(&b, &x, 4);
      h = (h ^ b) * 1099511628211ull;
    }
    return h;
  }
  // Ramp slope over [f, f + n) in units of the rate-1 slope.
  static double rate(const std::vector<float>& out, int64_t f, int n = 100) {
    const double unit = kVol / static_cast<double>(kRampLen);
    return (static_cast<double>(out[(f + n) * 2]) - static_cast<double>(out[f * 2])) / n / unit;
  }
  static double rms(const std::vector<float>& out, int64_t from, int64_t to, int side = 0) {
    double s = 0;
    for (int64_t f = from; f < to; ++f) s += static_cast<double>(out[f * 2 + side]) * out[f * 2 + side];
    return std::sqrt(s / static_cast<double>(to - from));
  }
  static int64_t lastNonZero(const std::vector<float>& out) {
    for (int64_t f = static_cast<int64_t>(out.size() / 2) - 1; f >= 0; --f)
      if (out[f * 2] != 0.f) return f;
    return -1;
  }
  // Frequency from positive-going zero crossings in [a, b) frames.
  static double freq(const std::vector<float>& out, int64_t a, int64_t b) {
    double first = -1, last = -1;
    int n = 0;
    for (int64_t f = a + 1; f < b; ++f) {
      const double x0 = out[(f - 1) * 2], x1 = out[f * 2];
      if (x0 < 0 && x1 >= 0) {
        const double t = static_cast<double>(f - 1) + x0 / (x0 - x1);
        if (first < 0) first = t;
        else ++n;
        last = t;
      }
    }
    return n > 0 ? kRate * n / (last - first) : 0.0;
  }
  void sineSynth(int s) {
    ASSERT_EQ(musian_synth_param(eng_, s, sp::kOsc1Wave, sp::normChoice(sp::kWaveSine, sp::kWaveCount)), 0);
  }
  // Golden fixtures (same as sampler_params_test / note_fx_test).
  const std::vector<MusianNoteEx> kFix = {note(0, 30, 72, 1.f), note(24, 50, 79, 0.6f), note(96, 24, 60, 0.9f),
                                          note(150, 100, 84, 0.5f)};
  uint64_t samplerFixture() {
    const int a = channel(30000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 330.0 * i / kRate)); },
                          "sine.wav");
    const int b = dc(9000, 0.3f, "dcfix.wav");
    EXPECT_EQ(setEx(a, kFix), 0);
    for (int s : {0, 3, 4, 8, 11, 15}) EXPECT_EQ(musian_set_step(eng_, b, s, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, b, -0.4f), 0);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }
  uint64_t synthFixture() {
    const int s = synth();
    EXPECT_EQ(setEx(s, kFix), 0);
    for (int st : {2, 5, 9, 13}) EXPECT_EQ(musian_set_step(eng_, s, st, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, s, 0.3f), 0);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(NoteProps, ExDefaultsSamplerGolden) { EXPECT_EQ(samplerFixture(), 0xab17ce02cd4e9790ull); }
TEST_F(NoteProps, ExDefaultsSynthGolden) { EXPECT_EQ(synthFixture(), 0xd5ed2a6be475924bull); }

TEST_F(NoteProps, OldApiEqualsExDefaults) {
  const int a = ramp();
  ASSERT_EQ(setOld(a, kFix), 0);
  musian_play(eng_);
  const auto o1 = render(60000);
  musian_stop(eng_);
  render(4000);
  musian_seek(eng_, 0);
  ASSERT_EQ(setEx(a, kFix), 0);
  musian_play(eng_);
  const auto o2 = render(60000);
  EXPECT_EQ(hash(o1), hash(o2));
}

TEST_F(NoteProps, ApiValidatesSizeVersionAndRanges) {
  const int ch = dc();
  EXPECT_EQ(sizeof(MusianNoteEx), 48u);
  EXPECT_EQ(setEx(ch, {}), 0);
  EXPECT_EQ(musian_set_channel_notes_ex(eng_, ch, nullptr, 0), 0);
  EXPECT_EQ(musian_set_channel_notes_ex(eng_, ch, nullptr, 1), -1);
  EXPECT_EQ(musian_set_channel_notes_ex(nullptr, ch, nullptr, 0), -1);
  EXPECT_EQ(setEx(999, {note(0, 24, 72)}), -100);
  const MusianNoteEx ok = note(0, 24, 72);
  EXPECT_EQ(musian_set_channel_notes_ex_in(eng_, 1, ch, &ok, 1), 0);
  EXPECT_EQ(musian_set_channel_notes_ex_in(eng_, 77, ch, &ok, 1), -1);
  EXPECT_EQ(musian_set_channel_notes_ex_in(eng_, -1, ch, &ok, 1), -1);
  std::vector<std::function<void(MusianNoteEx&)>> bad = {
      [](MusianNoteEx& n) { n.size = 44; },        [](MusianNoteEx& n) { n.size = 52; },
      [](MusianNoteEx& n) { n.version = 0; },      [](MusianNoteEx& n) { n.version = 2; },
      [](MusianNoteEx& n) { n.pan = 1.01f; },      [](MusianNoteEx& n) { n.pan = NAN; },
      [](MusianNoteEx& n) { n.release = -0.1f; },  [](MusianNoteEx& n) { n.release = 1.1f; },
      [](MusianNoteEx& n) { n.mod_x = -1.5f; },    [](MusianNoteEx& n) { n.mod_y = 2.f; },
      [](MusianNoteEx& n) { n.fine_pitch = 1.2f; }, [](MusianNoteEx& n) { n.color = 16; },
      [](MusianNoteEx& n) { n.slide = 2; },        [](MusianNoteEx& n) { n.porta = 3; },
      [](MusianNoteEx& n) { n.muted = 2; },        [](MusianNoteEx& n) { n.pitch = 128; },
      [](MusianNoteEx& n) { n.velocity = 1.5f; },  [](MusianNoteEx& n) { n.length_ticks = 0; },
      [](MusianNoteEx& n) { n.start_ticks = -1; }};
  for (size_t i = 0; i < bad.size(); ++i) {
    MusianNoteEx n = note(0, 24, 72);
    bad[i](n);
    EXPECT_EQ(setEx(ch, {note(0, 24, 72), n}), -1) << i;
  }
  MusianNoteEx edge = note(0, 24, 72);
  edge.pan = -1.f;
  edge.release = 1.f;
  edge.mod_x = 1.f;
  edge.mod_y = -1.f;
  edge.fine_pitch = -1.f;
  edge.color = 15;
  edge.slide = edge.porta = 1;
  EXPECT_EQ(setEx(ch, {edge}), 0);
}

TEST_F(NoteProps, PanAddsToChannelPanClamped) {
  const int ch = dc();
  MusianNoteEx n = note(0, 96, 72);
  n.pan = 1.f;
  ASSERT_EQ(setEx(ch, {n}), 0);
  musian_play(eng_);
  auto out = render(4000);
  EXPECT_NEAR(out[2000 * 2], 0.f, 1e-6);
  EXPECT_NEAR(out[2000 * 2 + 1], kVol * std::sqrt(2.f) * 0.5f, 1e-5);
  musian_stop(eng_);
  render(30000);
  musian_seek(eng_, 0);
  ASSERT_EQ(musian_set_channel_pan(eng_, ch, -0.4f), 0);
  n.pan = -1.f;  // -1.4 -> clamped -1
  ASSERT_EQ(setEx(ch, {n}), 0);
  musian_play(eng_);
  out = render(4000);
  EXPECT_NEAR(out[2000 * 2], kVol * std::sqrt(2.f) * 0.5f, 1e-5);
  EXPECT_NEAR(out[2000 * 2 + 1], 0.f, 1e-6);
}

TEST_F(NoteProps, FinePitchCentsExact) {
  const int ch = ramp();
  MusianNoteEx a = note(0, 24, 72), b = note(96, 24, 72);
  a.fine_pitch = 0.5f;
  b.fine_pitch = -1.f;
  ASSERT_EQ(setEx(ch, {a, b}), 0);
  musian_play(eng_);
  const auto out = render(30000);
  EXPECT_NEAR(rate(out, 1000), std::exp2(50.0 / 1200.0), 1e-4);
  EXPECT_NEAR(rate(out, 24000 + 1000), std::exp2(-1.0 / 12.0), 1e-4);
}

TEST_F(NoteProps, ReleaseScalesVolumeEnvelopeReleaseOnlyWhenOn) {
  auto tailOf = [this](float rel, bool envOn) {
    const int ch = dc(4 * kRate, 0.5f, "dc" + std::to_string(rel) + (envOn ? "on" : "off") + ".wav");
    if (envOn) {
      EXPECT_EQ(musian_channel_ins_param(eng_, ch, 1, 0, 1), 0);
      EXPECT_EQ(musian_channel_ins_param(eng_, ch, 1, 6, static_cast<float>(std::cbrt(0.1 / 10.0))), 0);  // 0.1 s
    }
    MusianNoteEx n = note(0, 96, 72);  // note-off at 24000
    n.release = rel;
    EXPECT_EQ(setEx(ch, {n}), 0);
    musian_play(eng_);
    const auto out = render(60000);
    musian_stop(eng_);
    render(2000);
    musian_seek(eng_, 0);
    EXPECT_EQ(musian_remove_channel(eng_, ch), 0);
    return lastNonZero(out) - 24000;
  };
  EXPECT_NEAR(static_cast<double>(tailOf(0.5f, true)), 4800, 20);
  EXPECT_NEAR(static_cast<double>(tailOf(1.f, true)), 19200, 40);
  EXPECT_NEAR(static_cast<double>(tailOf(0.f, true)), 1200, 20);
  EXPECT_NEAR(static_cast<double>(tailOf(0.75f, true)), 9600, 30);  // x2
  // Volume envelope off: no effect (the 10 ms declick-out only).
  EXPECT_EQ(tailOf(1.f, false), tailOf(0.5f, false));
}

TEST_F(NoteProps, ModXModYOffsetSamplerFilter) {
  auto level = [this](float mx, float my) {
    const int ch = sine(2000.0, "s" + std::to_string(mx) + "_" + std::to_string(my) + ".wav");
    EXPECT_EQ(musian_channel_ins_param(eng_, ch, 5, 0, 0.5f), 0);  // cutoff ~632 Hz
    MusianNoteEx n = note(0, 96, 72);
    n.mod_x = mx;
    n.mod_y = my;
    EXPECT_EQ(setEx(ch, {n}), 0);
    musian_play(eng_);
    const auto out = render(20000);
    musian_stop(eng_);
    render(30000);
    musian_seek(eng_, 0);
    EXPECT_EQ(musian_remove_channel(eng_, ch), 0);
    return rms(out, 4000, 20000);
  };
  const double base = level(0.f, 0.f);
  EXPECT_GT(level(0.5f, 0.f), base * 3.0);   // cutoff fully open
  EXPECT_LT(level(-0.3f, 0.f), base * 0.5);  // lower cutoff
  EXPECT_GT(std::fabs(level(0.f, 1.f) - base), base * 0.05);  // resonance moves the response
}

TEST_F(NoteProps, SlideGlidesExactlyOverItsLength) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {note(0, 192, 72), slideNote(48, 24, 84)}), 0);  // slide 12000..18000
  musian_play(eng_);
  const auto out = render(30000);
  EXPECT_NEAR(rate(out, 6000), 1.0, 1e-3);
  EXPECT_NEAR(rate(out, 11890), 1.0, 1e-3);                 // untouched before the slide
  EXPECT_NEAR(rate(out, 15000 - 5, 10), std::sqrt(2.0), 2e-3);  // halfway: 6 semitones
  EXPECT_NEAR(rate(out, 18000), 2.0, 1e-3);                 // lands on the slide pitch
  EXPECT_NEAR(rate(out, 25000), 2.0, 1e-3);                 // and stays
  // Position = integral of the rate: 12000 + 6000 * (2 - 1) / ln 2 + 2 (t - 18000).
  const double unit = kVol / static_cast<double>(kRampLen);
  const double expect = 12000.0 + 6000.0 / std::log(2.0) + 2.0 * 2000.0;
  EXPECT_NEAR(out[20000 * 2] / unit, expect, 2.0);
}

TEST_F(NoteProps, ChainedSlides) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {note(0, 240, 72), slideNote(48, 24, 84), slideNote(96, 24, 60)}), 0);
  musian_play(eng_);
  const auto out = render(40000);
  EXPECT_NEAR(rate(out, 20000), 2.0, 1e-3);
  EXPECT_NEAR(rate(out, 24000 + 3000 - 5, 10), 1.0, 2e-3);  // halfway 84 -> 60 = 72
  EXPECT_NEAR(rate(out, 31000), 0.5, 1e-3);
}

TEST_F(NoteProps, ColorGroupsSlideIndependently) {
  const int ch = ramp();
  MusianNoteEx b = note(0, 192, 60);
  b.color = 3;
  ASSERT_EQ(setEx(ch, {note(0, 192, 72), b, slideNote(48, 24, 84, 3)}), 0);
  musian_play(eng_);
  const auto out = render(30000);
  EXPECT_NEAR(rate(out, 6000), 1.5, 1e-3);
  EXPECT_NEAR(rate(out, 20000), 3.0, 1e-3);  // only color 3 (60 -> 84) moved
}

TEST_F(NoteProps, SlideWithoutVoiceIsSilentAndStartsNothing) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {slideNote(0, 24, 84), slideNote(48, 96, 60)}), 0);
  musian_play(eng_);
  const auto out = render(50000);
  EXPECT_EQ(lastNonZero(out), -1);
  // A slide after the note ended (released) does nothing either.
  musian_stop(eng_);
  render(2000);
  musian_seek(eng_, 0);
  ASSERT_EQ(setEx(ch, {note(0, 24, 72), slideNote(48, 24, 84)}), 0);
  musian_play(eng_);
  const auto o2 = render(30000);
  EXPECT_LT(lastNonZero(o2), 6000 + 600);
}

TEST_F(NoteProps, SlideOnMonoPortaAndCutChannelNoRetrigger) {
  const int ch = ramp();
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 11, 1.f), 0);  // mono
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 12, 1.f), 0);  // porta
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 13, 100.f), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 14, 1.f), 0);  // cuts itself
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 15, 1.f), 0);
  ASSERT_EQ(setEx(ch, {note(0, 192, 72), slideNote(48, 24, 84)}), 0);
  musian_play(eng_);
  const auto out = render(30000);
  for (int64_t f = 11000; f < 20000; ++f) ASSERT_GT(out[(f + 1) * 2], out[f * 2]) << f;  // continuous, no restart
  EXPECT_NEAR(rate(out, 15000 - 5, 10), std::sqrt(2.0), 2e-3);  // one glide (not doubled by porta)
  EXPECT_NEAR(rate(out, 19000), 2.0, 1e-3);
}

TEST_F(NoteProps, PortaGlidesFromPreviousNote) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {note(0, 24, 72), portaNote(48, 48, 84)}), 0);  // porta at 12000, 50 ms = 2400
  musian_play(eng_);
  const auto out = render(30000);
  EXPECT_NEAR(rate(out, 12000, 5), 1.0, 0.01);
  EXPECT_NEAR(rate(out, 13200 - 5, 10), std::sqrt(2.0), 2e-3);
  EXPECT_NEAR(rate(out, 14500), 2.0, 1e-3);
  // Channel slide time sets the porta time.
  musian_stop(eng_);
  render(30000);
  musian_seek(eng_, 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 13, 200.f), 0);  // 9600 frames
  musian_play(eng_);
  const auto o2 = render(30000);
  EXPECT_NEAR(rate(o2, 12000 + 4800 - 5, 10), std::sqrt(2.0), 2e-3);
  EXPECT_NEAR(rate(o2, 12000 + 9700), 2.0, 1e-3);
}

TEST_F(NoteProps, PortaFirstNoteNoGlideThenAcrossLoopWrap) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {portaNote(0, 24, 72), note(192, 24, 84)}), 0);  // 16-step loop = 96000
  musian_play(eng_);
  const auto out = render(96000 + 6000);
  EXPECT_NEAR(rate(out, 0, 10), 1.0, 1e-3);  // nothing before it: own pitch
  EXPECT_NEAR(rate(out, 96000, 5), 2.0, 0.01);  // after the wrap: from 84
  EXPECT_NEAR(rate(out, 96000 + 1200 - 5, 10), std::sqrt(2.0), 2e-3);
  EXPECT_NEAR(rate(out, 96000 + 2500), 1.0, 1e-3);
}

TEST_F(NoteProps, PreviewDoesNotFeedPortaMemory) {
  const int ch = ramp();
  ASSERT_EQ(setEx(ch, {portaNote(0, 24, 72)}), 0);
  musian_stop(eng_);
  render(4000);
  ASSERT_EQ(musian_preview_note(eng_, ch, 84, 0.8f), 0);  // stopped: piano-roll key preview
  render(kRate * 8);                                       // preview fully ends
  musian_play(eng_);
  const auto out = render(6000);
  EXPECT_NEAR(rate(out, 500, 100), 1.0, 1e-3);  // first porta note: own pitch, no glide from 84
}

TEST_F(NoteProps, EchoCopiesPropertiesSlideBypassesNoteFx) {
  const int ch = ramp();
  ASSERT_EQ(musian_channel_misc_param(eng_, ch, 13, 1.f), 0);  // one echo
  ASSERT_EQ(musian_channel_misc_param(eng_, ch, 14, 4.f), 0);  // 4 steps = 24000
  ASSERT_EQ(musian_channel_misc_param(eng_, ch, 15, 1.f), 0);  // full velocity
  MusianNoteEx n = note(0, 24, 72);
  n.fine_pitch = 0.5f;
  ASSERT_EQ(setEx(ch, {n}), 0);
  musian_play(eng_);
  const auto out = render(30000);
  EXPECT_NEAR(rate(out, 24000 + 1000), std::exp2(50.0 / 1200.0), 1e-4);  // the echo keeps the fine pitch
  musian_stop(eng_);
  render(30000);
  musian_seek(eng_, 0);
  ASSERT_EQ(musian_channel_misc_param(eng_, ch, 19, 12.f), 0);  // echoes an octave up
  ASSERT_EQ(setEx(ch, {note(0, 384, 72), slideNote(48, 24, 84)}), 0);
  musian_play(eng_);
  const auto o2 = render(50000);
  EXPECT_NEAR(rate(o2, 20000), 2.0, 1e-3);
  // Note (now 84) + its echo (84): an echoed slide would take both to 96 (8).
  EXPECT_NEAR(rate(o2, 45000), 4.0, 1e-3);
}

TEST_F(NoteProps, SynthFinePitchReleaseAndModX) {
  const int s = synth();
  sineSynth(s);
  MusianNoteEx n = note(0, 96, 72);
  n.fine_pitch = 0.5f;
  ASSERT_EQ(setEx(s, {n}), 0);
  musian_play(eng_);
  auto out = render(24000);
  const double c5 = 440.0 * std::exp2(3.0 / 12.0);
  EXPECT_NEAR(freq(out, 4000, 20000), c5 * std::exp2(0.5 / 12.0), 0.5);
  // Release x4 makes the tail longer; Mod X lowers the cutoff (saw).
  auto tail = [this, s](float rel) {
    musian_stop(eng_);
    render(96000);
    musian_seek(eng_, 0);
    MusianNoteEx m = note(0, 24, 72);
    m.release = rel;
    EXPECT_EQ(setEx(s, {m}), 0);
    EXPECT_EQ(musian_synth_param(eng_, s, sp::kAmpRelease, sp::normTime(0.2, sp::kEnvMaxSec)), 0);
    musian_play(eng_);
    const auto o = render(96000);
    return lastNonZero(o);
  };
  const int64_t t1 = tail(0.5f), t4 = tail(1.f), tq = tail(0.f);
  EXPECT_GT(t4 - 6000, 2 * (t1 - 6000));
  EXPECT_LT(tq - 6000, (t1 - 6000) / 2);
  auto level = [this, s](float mx) {
    musian_stop(eng_);
    render(96000);
    musian_seek(eng_, 0);
    EXPECT_EQ(musian_synth_param(eng_, s, sp::kOsc1Wave, sp::normChoice(sp::kWaveSaw, sp::kWaveCount)), 0);
    MusianNoteEx m = note(0, 96, 72);
    m.mod_x = mx;
    EXPECT_EQ(setEx(s, {m}), 0);
    musian_play(eng_);
    const auto o = render(20000);
    return rms(o, 4000, 20000);
  };
  EXPECT_LT(level(-0.6f), level(0.f) * 0.6);
}

TEST_F(NoteProps, SynthSlideAndPorta) {
  const int s = synth();
  sineSynth(s);
  ASSERT_EQ(setEx(s, {note(0, 192, 72), slideNote(48, 24, 84)}), 0);
  musian_play(eng_);
  auto out = render(40000);
  const double c5 = 440.0 * std::exp2(3.0 / 12.0);
  EXPECT_NEAR(freq(out, 2000, 11500), c5, 0.5);
  EXPECT_NEAR(freq(out, 19000, 40000), 2 * c5, 1.0);
  EXPECT_NEAR(freq(out, 14500, 15500), c5 * std::sqrt(2.0), 15.0);
  // Slide with no voice: silent.
  musian_stop(eng_);
  render(96000);
  musian_seek(eng_, 0);
  ASSERT_EQ(setEx(s, {slideNote(0, 96, 84)}), 0);
  musian_play(eng_);
  EXPECT_EQ(lastNonZero(render(30000)), -1);
  // Porta: starts at the previous note's pitch, reaches its own in 50 ms.
  musian_stop(eng_);
  render(96000);
  musian_seek(eng_, 0);
  ASSERT_EQ(setEx(s, {note(0, 24, 72), portaNote(48, 96, 84)}), 0);
  musian_play(eng_);
  out = render(40000);
  EXPECT_LT(freq(out, 12000, 12600), c5 * 1.5);
  EXPECT_NEAR(freq(out, 15000, 30000), 2 * c5, 1.0);
}

TEST_F(NoteProps, ExportEqualsRealtimeAtOddBlockSizes) {
  std::vector<uint64_t> hs;
  for (int block : {509, 37, 1, 4096}) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 120.0);
    const int a = ramp("r" + std::to_string(block) + ".wav");
    const int s = synth();
    MusianNoteEx p = portaNote(96, 24, 79);
    p.pan = 0.3f;
    p.mod_x = -0.2f;
    p.release = 0.8f;
    MusianNoteEx f = note(150, 60, 60);
    f.fine_pitch = -0.3f;
    f.color = 2;
    const std::vector<MusianNoteEx> ns = {note(0, 192, 72), slideNote(30, 37, 84), p, f, slideNote(170, 13, 67, 2)};
    EXPECT_EQ(setEx(a, ns), 0);
    EXPECT_EQ(setEx(s, ns), 0);
    musian_play(eng_);
    hs.push_back(hash(render(2 * 96000 + 3000, block)));
    std::swap(e, eng_);
    musian_destroy(e);
  }
  for (size_t i = 1; i < hs.size(); ++i) EXPECT_EQ(hs[i], hs[0]) << i;
}
