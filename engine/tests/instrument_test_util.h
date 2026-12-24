#pragma once
// Shared fixture of the instrument tests (plan 24), through the C API.
#include <gtest/gtest.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <initializer_list>
#include <iterator>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"
#include "test_dir.h"
#include "wav_test_util.h"

namespace insttest {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

inline MusianNoteEx note(int32_t start, int32_t len, uint8_t pitch, float vel = 1.f) {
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
inline MusianNoteEx slideNote(int32_t start, int32_t len, uint8_t pitch) {
  MusianNoteEx n = note(start, len, pitch);
  n.slide = 1;
  return n;
}
inline MusianNoteEx portaNote(int32_t start, int32_t len, uint8_t pitch) {
  MusianNoteEx n = note(start, len, pitch);
  n.porta = 1;
  return n;
}
inline MusianStepEx step(uint8_t pitch, float vel = 0.78f, uint8_t rep = 0) {
  MusianStepEx s{};
  s.size = sizeof(MusianStepEx);
  s.version = MUSIAN_STEP_EX_VERSION;
  s.velocity = vel;
  s.release = 0.5f;
  s.pitch = pitch;
  s.rep = rep;
  s.on = 1;
  return s;
}

inline uint64_t hashBytes(const void* p, size_t n, uint64_t h = 1469598103934665603ull) {
  const auto* b = static_cast<const uint8_t*>(p);
  for (size_t i = 0; i < n; ++i) h = (h ^ b[i]) * 1099511628211ull;
  return h;
}
inline uint64_t hash(const std::vector<float>& v) { return hashBytes(v.data(), v.size() * sizeof(float)); }
inline float peak(const std::vector<float>& v, int64_t from = 0, int64_t to = -1) {
  float m = 0;
  const size_t end = to < 0 ? v.size() : std::min(v.size(), static_cast<size_t>(to) * 2);
  for (size_t i = static_cast<size_t>(from) * 2; i < end; ++i) m = std::max(m, std::fabs(v[i]));
  return m;
}
inline bool finite(const std::vector<float>& v) {
  return std::all_of(v.begin(), v.end(), [](float x) { return std::isfinite(x); });
}
// Largest jump between neighbouring frames of one side.
inline float maxStep(const std::vector<float>& v, int64_t from, int64_t to, int side = 0) {
  float m = 0;
  for (int64_t f = from + 1; f < to; ++f)
    m = std::max(m, std::fabs(v[static_cast<size_t>(f * 2 + side)] - v[static_cast<size_t>((f - 1) * 2 + side)]));
  return m;
}
inline double rms(const std::vector<float>& v, int64_t from, int64_t to, int side = 0) {
  double s = 0;
  for (int64_t f = from; f < to; ++f) s += std::pow(static_cast<double>(v[static_cast<size_t>(f * 2 + side)]), 2);
  return std::sqrt(s / static_cast<double>(to - from));
}
// Frequency from positive-going zero crossings in [a, b) frames.
inline double freq(const std::vector<float>& out, int64_t a, int64_t b, int side = 0) {
  double first = -1, last = -1;
  int n = 0;
  for (int64_t f = a + 1; f < b; ++f) {
    const double x0 = out[static_cast<size_t>((f - 1) * 2 + side)], x1 = out[static_cast<size_t>(f * 2 + side)];
    if (x0 < 0 && x1 >= 0) {
      const double t = static_cast<double>(f - 1) + x0 / (x0 - x1);
      if (first < 0) first = t;
      else ++n;
      last = t;
    }
  }
  return n > 0 ? kRate * n / (last - first) : 0.0;
}

class InstrumentTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = processTempDir() / ::testing::UnitTest::GetInstance()->current_test_info()->name();
    std::filesystem::create_directories(dir_);
    eng_ = open();
  }
  void TearDown() override { musian_destroy(eng_); }
  static MusianEngine* open(double bpm = 120.0) {
    MusianEngine* e = musian_create(kRate);
    EXPECT_NE(e, nullptr);
    EXPECT_EQ(musian_set_bpm(e, bpm), 0);
    return e;
  }
  void reopen(double bpm = 120.0) {
    musian_destroy(eng_);
    eng_ = open(bpm);
  }
  std::string wav(int64_t frames, const std::function<float(int64_t)>& f, const std::string& name) {
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i) data[static_cast<size_t>(i * 2)] = data[static_cast<size_t>(i * 2 + 1)] = f(i);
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
  std::string sineWav(double hz, int64_t frames, const std::string& name, float amp = 0.5f) {
    return wav(frames, [=](int64_t i) { return amp * static_cast<float>(std::sin(2 * kPi * hz * static_cast<double>(i) / kRate)); },
               name);
  }
  int notes(int ch, const std::vector<MusianNoteEx>& ns) {
    return musian_set_channel_notes_ex(eng_, ch, ns.data(), static_cast<int>(ns.size()));
  }
  // Renders `frames` in blocks taken in turn from `blocks`.
  std::vector<float> render(int64_t frames, std::initializer_list<int> blocks = {509}) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    size_t k = 0;
    for (int64_t f = 0; f < frames;) {
      const int n = static_cast<int>(std::min<int64_t>(blocks.begin()[k++ % blocks.size()], frames - f));
      musian_render_offline(eng_, out.data() + f * 2, n);
      f += n;
    }
    return out;
  }
  // Exports the pattern (range 1) or song (0) as 32-bit float stereo.
  wavtest::Wav exportWav(int range, bool cutTail, const std::string& name = "out.wav") {
    const std::string path = (dir_ / name).string();
    EXPECT_EQ(musian_export_start(eng_, path.c_str(), 2, 2, range, cutTail ? 1 : 0, 0), 0);
    for (int i = 0; i < 60000 && musian_export_state(eng_) == 1; ++i)
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    EXPECT_EQ(musian_export_state(eng_), 2);
    return wavtest::read(path);
  }

  int instrument(int type) {
    const int ch = musian_add_instrument_channel(eng_, type);
    EXPECT_GT(ch, 0);
    return ch;
  }
  void param(int ch, int p, float v) { EXPECT_EQ(musian_instrument_param(eng_, ch, p, v), 0) << p; }

  // setup() fills a fresh engine's pattern 1 (16 steps at 120 BPM: 96000
  // frames). The render must not depend on the block size, and an export made
  // after other things played must equal it.
  void expectDeterministic(const std::function<void()>& setup) {
    constexpr int64_t kLen = 96000;
    reopen();
    setup();
    musian_play(eng_);
    const std::vector<float> a = render(kLen);
    ASSERT_GT(peak(a), 0.01f);
    ASSERT_TRUE(finite(a));
    reopen();
    setup();
    musian_play(eng_);
    const std::vector<float> b = render(kLen, {64, 1, 4096, 333, 17});
    for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << "block size, frame " << i / 2;
    render(12345);
    const wavtest::Wav w = exportWav(1, true);
    ASSERT_TRUE(w.ok);
    ASSERT_EQ(w.floats.size(), a.size());
    for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], w.floats[i]) << "export, frame " << i / 2;
  }
  // Notes with every property, NoteFx (arp, echo), rep / wrapped steps, INS
  // left alone, two channels under a layer.
  void busyPattern(int a, int b) {
    std::vector<MusianNoteEx> ns = {note(0, 60, 72, 0.9f),   note(20, 90, 76, 0.7f),  slideNote(40, 24, 79),
                                    note(96, 70, 74, 0.8f),  portaNote(130, 60, 81), note(200, 40, 73, 0.5f),
                                    note(240, 100, 72),      note(300, 60, 87, 0.4f)};
    ns[3].pan = -0.6f;
    ns[3].fine_pitch = 0.37f;
    ns[5].mod_x = -0.4f;
    ns[5].mod_y = 0.5f;
    ns[6].release = 0.9f;
    EXPECT_EQ(notes(a, ns), 0);
    const std::pair<int, float> fx[] = {{7, 3.f}, {8, 2.f}, {13, 3.f}, {14, 1.5f}, {16, 0.5f}, {20, 0.3f}, {22, 0.4f}};
    for (const auto& [p, v] : fx) EXPECT_EQ(musian_channel_misc_param(eng_, a, p, v), 0);
    const int layer = musian_add_layer_channel(eng_);
    const int kids[] = {a, b};
    EXPECT_EQ(musian_set_layer_children(eng_, layer, kids, 2), 0);
    MusianStepEx s = step(75, 0.6f, 3);
    EXPECT_EQ(musian_set_step_ex(eng_, layer, 2, &s), 0);
    s = step(72, 1.f, 4);
    s.shift = 0.9f;  // the last hits wrap to the next pass
    EXPECT_EQ(musian_set_step_ex(eng_, b, 15, &s), 0);
    EXPECT_EQ(musian_set_step(eng_, b, 6, 1), 0);
  }

  std::filesystem::path dir_;
  MusianEngine* eng_ = nullptr;
};

// Level in dB of everything that is not a multiple of f0 (nor DC), relative
// to the whole, over n frames from `from` (Blackman-Harris DFT at every bin).
inline double aliasDb(const std::vector<float>& out, int64_t from, int n, double f0, int side = 0) {
  std::vector<double> x(static_cast<size_t>(n));
  for (int i = 0; i < n; ++i) {
    const double t = 2 * kPi * i / n;
    x[static_cast<size_t>(i)] = out[static_cast<size_t>((from + i) * 2 + side)] *
                                (0.35875 - 0.48829 * std::cos(t) + 0.14128 * std::cos(2 * t) - 0.01168 * std::cos(3 * t));
  }
  double all = 0, bad = 0;
  for (int k = 5; k < n / 2; ++k) {
    // Goertzel power of bin k.
    const double c = 2 * std::cos(2 * kPi * k / n);
    double s1 = 0, s2 = 0;
    for (const double v : x) {
      const double s0 = v + c * s1 - s2;
      s2 = s1;
      s1 = s0;
    }
    const double p = s1 * s1 + s2 * s2 - c * s1 * s2;
    all += p;
    const double f = static_cast<double>(k) * kRate / n, h = std::round(f / f0);
    if (h < 1 || std::fabs(f - h * f0) > 5.0 * kRate / n) bad += p;
  }
  return 10 * std::log10(bad / all + 1e-30);
}

// Energy per Hz between two frequencies of the first `sec` seconds, whatever
// the sample rate (dB, any reference).
inline double bandDb(const std::vector<float>& out, int rate, double sec, double lo, double hi) {
  const int n = static_cast<int>(sec * rate);
  double sum = 0;
  for (double f = lo; f < hi; f += 1.0 / sec) {
    const double c = 2 * std::cos(2 * kPi * f / rate);
    double s1 = 0, s2 = 0;
    for (int i = 0; i < n; ++i) {
      const double s0 = out[static_cast<size_t>(i * 2)] + c * s1 - s2;
      s2 = s1;
      s1 = s0;
    }
    sum += s1 * s1 + s2 * s2 - c * s1 * s2;
  }
  return 10 * std::log10(sum / (static_cast<double>(rate) * rate) + 1e-30);
}

}  // namespace insttest
