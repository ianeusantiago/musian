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

  std::filesystem::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace insttest
