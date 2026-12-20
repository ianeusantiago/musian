// Plan 21: Layer channels (one channel that triggers several).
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

class Layer : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_layer_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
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
  int sine(double hz, const std::string& name) {
    const int64_t frames = kRate;
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i)
      data[i * 2] = data[i * 2 + 1] = 0.4f * static_cast<float>(std::sin(2 * kPi * hz * i / kRate));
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
  static double rms(const std::vector<float>& out) {
    double s = 0;
    for (float x : out) s += static_cast<double>(x) * x;
    return std::sqrt(s / static_cast<double>(out.size()));
  }
  int setChildren(int layer, const std::vector<int>& ids) {
    return musian_set_layer_children(eng_, layer, ids.empty() ? nullptr : ids.data(), static_cast<int>(ids.size()));
  }
  std::vector<int> children(int layer) {
    int buf[16];
    const int n = musian_layer_children(eng_, layer, buf, 16);
    EXPECT_GE(n, 0);
    return std::vector<int>(buf, buf + std::max(0, n));
  }
  // Steps 0, 4, 9 and a note on `ch` (pitch 79 at tick 300).
  void pattern(int ch) {
    for (int s : {0, 4, 9}) EXPECT_EQ(musian_set_step(eng_, ch, s, 1), 0);
    const int32_t st = 300, len = 60;
    const uint8_t p = 79;
    const float v = 0.7f;
    EXPECT_EQ(musian_set_channel_notes(eng_, ch, &st, &len, &p, &v, nullptr, 1), 0);
  }
  using Setup = std::function<void(int a, int b)>;
  // Renders children a, b set up by `setup`; triggered by a layer or directly.
  uint64_t run(bool viaLayer, const Setup& setup, const std::string& tag) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 120.0);
    const int a = sine(330.0, "a" + tag + ".wav");
    const int b = musian_add_synth_channel(eng_);
    setup(a, b);
    if (viaLayer) {
      const int l = musian_add_layer_channel(eng_);
      EXPECT_GT(l, 0);
      EXPECT_EQ(setChildren(l, {a, b}), 0);
      pattern(l);
    } else {
      pattern(a);
      pattern(b);
    }
    musian_play(eng_);
    const uint64_t h = hash(render(2 * 96000));
    std::swap(e, eng_);
    musian_destroy(e);
    return h;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(Layer, TriggersChildrenLikeDirect) {
  const Setup none = [](int, int) {};
  EXPECT_EQ(run(true, none, "l"), run(false, none, "d"));
}

TEST_F(Layer, NoteFxAndMonoPortaChildrenBehaveAsDirect) {
  const Setup s = [this](int a, int b) {
    EXPECT_EQ(musian_channel_sampler_param(eng_, a, 11, 1.f), 0);  // mono
    EXPECT_EQ(musian_channel_sampler_param(eng_, a, 12, 1.f), 0);  // porta
    EXPECT_EQ(musian_channel_misc_param(eng_, b, 7, 1.f), 0);       // arp up
    EXPECT_EQ(musian_channel_misc_param(eng_, b, 11, 1.f), 0);      // major chord
    EXPECT_EQ(musian_channel_misc_param(eng_, b, 13, 2.f), 0);      // echoes
  };
  EXPECT_EQ(run(true, s, "l"), run(false, s, "d"));
}

TEST_F(Layer, ApiValidationAndCycles) {
  const int a = sine(330.0, "a.wav");
  const int l1 = musian_add_layer_channel(eng_);
  const int l2 = musian_add_layer_channel(eng_);
  ASSERT_GT(l1, 0);
  ASSERT_GT(l2, l1);
  EXPECT_EQ(setChildren(a, {l1}), -1);       // not a layer
  EXPECT_EQ(setChildren(999, {a}), -100);    // unknown layer
  EXPECT_EQ(setChildren(l1, {999}), -100);   // unknown child
  EXPECT_EQ(musian_set_layer_children(eng_, l1, nullptr, 1), -1);
  EXPECT_EQ(setChildren(l1, {l1}), -2);      // self
  EXPECT_EQ(setChildren(l1, {l2, a}), 0);
  EXPECT_EQ(setChildren(l2, {l1}), -2);      // cycle
  EXPECT_EQ(children(l2), std::vector<int>{});
  EXPECT_EQ(children(l1), (std::vector<int>{l2, a}));
  EXPECT_EQ(musian_layer_children(eng_, a, nullptr, 0), -1);
  EXPECT_EQ(musian_layer_children(eng_, 999, nullptr, 0), -100);
  EXPECT_EQ(musian_layer_children(eng_, l1, nullptr, 0), 2);  // count only
  EXPECT_EQ(setChildren(l1, {a, a}), 0);                     // duplicates collapse
  EXPECT_EQ(children(l1), std::vector<int>{a});
}

TEST_F(Layer, DeletingAChildRemovesItFromLayers) {
  const int a = sine(330.0, "a.wav");
  const int b = sine(440.0, "b.wav");
  const int l = musian_add_layer_channel(eng_);
  ASSERT_EQ(setChildren(l, {a, b}), 0);
  ASSERT_EQ(musian_remove_channel(eng_, a), 0);
  EXPECT_EQ(children(l), std::vector<int>{b});
  // Re-set with the restored order (undo in the app re-adds and re-sets).
  ASSERT_EQ(setChildren(l, {b}), 0);
  EXPECT_EQ(children(l), std::vector<int>{b});
}

TEST_F(Layer, LayerHasNoAudioOfItsOwn) {
  const int l = musian_add_layer_channel(eng_);
  for (int s : {0, 4}) ASSERT_EQ(musian_set_step(eng_, l, s, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(rms(render(48000)), 0.0);
}

TEST_F(Layer, MuteAndSoloThroughLayer) {
  // mode 0 plain, 1 layer muted, 2 layer soloed, 3 reference: only `other`,
  // 4 reference: only the children (steps set on them directly).
  auto scene = [&](int mode) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 120.0);
    const std::string t = std::to_string(mode);
    const int a = sine(330.0, "a" + t + ".wav");
    const int b = sine(440.0, "b" + t + ".wav");
    const int other = sine(550.0, "c" + t + ".wav");
    const int l = musian_add_layer_channel(eng_);
    EXPECT_EQ(setChildren(l, {a, b}), 0);
    if (mode <= 2) {
      EXPECT_EQ(musian_set_step(eng_, l, 0, 1), 0);
      EXPECT_EQ(musian_set_step(eng_, other, 0, 1), 0);
    }
    if (mode == 1) EXPECT_EQ(musian_set_channel_mute(eng_, l, 1), 0);
    if (mode == 2) EXPECT_EQ(musian_set_channel_solo(eng_, l, 1), 0);
    if (mode == 3) EXPECT_EQ(musian_set_step(eng_, other, 0, 1), 0);
    if (mode == 4) {
      EXPECT_EQ(musian_set_step(eng_, a, 0, 1), 0);
      EXPECT_EQ(musian_set_step(eng_, b, 0, 1), 0);
    }
    musian_play(eng_);
    const auto out = render(6000);
    std::swap(e, eng_);
    musian_destroy(e);
    return out;
  };
  const auto all = scene(0);
  const auto onlyOther = scene(3);
  const auto onlyChildren = scene(4);
  ASSERT_GT(rms(all), rms(onlyOther));
  EXPECT_EQ(hash(scene(1)), hash(onlyOther));     // layer mute drops its triggers
  EXPECT_EQ(hash(scene(2)), hash(onlyChildren));  // layer solo solos its children
}

TEST_F(Layer, PreviewOnLayerPlaysChildren) {
  const int a = sine(330.0, "a.wav");
  const int l = musian_add_layer_channel(eng_);
  ASSERT_EQ(setChildren(l, {a}), 0);
  ASSERT_EQ(musian_preview_channel(eng_, l), 0);
  EXPECT_GT(rms(render(4800)), 0.0);
}
