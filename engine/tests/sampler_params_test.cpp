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

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

struct N {
  int32_t start, len;
  uint8_t pitch;
  float vel;
};

class SamplerParams : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_sparams_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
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
  // Ramp 0..1 over `frames`: the output value tells the read position.
  int ramp(int64_t frames, const std::string& name = "ramp.wav") {
    return channel(frames, [frames](int64_t i) { return static_cast<float>(i) / static_cast<float>(frames); }, name);
  }
  int dc(int64_t frames = kRate, float v = 0.5f, const std::string& name = "dc.wav") {
    return channel(frames, [v](int64_t) { return v; }, name);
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
  // Fixture project: sine + dc channels, steps, pitched/velocity notes, pan.
  uint64_t fixtureHash() {
    const int a = channel(30000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 330.0 * i / kRate)); },
                          "sine.wav");
    const int b = dc(9000, 0.3f, "dcfix.wav");
    EXPECT_EQ(setNotes(a, {{0, 30, 72, 1.f}, {24, 50, 79, 0.6f}, {96, 24, 60, 0.9f}, {150, 100, 84, 0.5f}}), 0);
    for (int s : {0, 3, 4, 8, 11, 15}) EXPECT_EQ(musian_set_step(eng_, b, s, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, b, -0.4f), 0);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

// Golden value captured from the engine before sampler params existed.
TEST_F(SamplerParams, DefaultsRenderBitIdentical) {
  const uint64_t h = fixtureHash();

  EXPECT_EQ(h, 0xab17ce02cd4e9790ull);
}
