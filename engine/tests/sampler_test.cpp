#include "core/sampler.h"

#include <gtest/gtest.h>

#include <cmath>
#include <memory>
#include <vector>

namespace {

constexpr int kRate = 48000;


musian::PatternSnapshot snapWithDc(int64_t frames, float value = 0.5f) {
  auto buf = std::make_shared<musian::AudioBuffer>();
  buf->channels = 2;
  buf->frames = frames;
  buf->data.assign(2, std::vector<float>(static_cast<size_t>(frames), value));
  musian::PatternSnapshot s;
  musian::Channel c;
  c.id = 1;
  c.buffer = buf;
  c.volume = 1.0f;
  c.steps.assign(512, 0);
  s.channels.push_back(c);
  return s;
}

}  // namespace

TEST(Sampler, VoiceCapIsThirtyTwo) {
  musian::Sampler sm(kRate);
  auto snap = snapWithDc(kRate * 4);
  for (int i = 0; i < 32; ++i) sm.trigger(1, 0);
  EXPECT_EQ(sm.activeVoices(), 32);
  EXPECT_EQ(sm.releasingVoices(), 0);
  sm.trigger(1, 0);  // 33rd: steals the oldest with a short fade
  EXPECT_EQ(sm.activeVoices(), 32);
  EXPECT_EQ(sm.releasingVoices(), 1);
  std::vector<float> l(480, 0.f), r(480, 0.f);  // 10 ms at 48 kHz
  sm.render(snap, l.data(), r.data(), 480);
  EXPECT_EQ(sm.releasingVoices(), 0);  // fade finished within 10 ms
  EXPECT_EQ(sm.activeVoices(), 32);
  // Fade is monotonic down from 33 voices to 32 (no jump above).
  EXPECT_LE(l.front(), 33 * 0.5f + 1e-3f);
  EXPECT_NEAR(l.back(), 32 * 0.5f, 0.05f);
  for (size_t i = 1; i < l.size(); ++i) EXPECT_LE(l[i], l[i - 1] + 1e-4f);
}

TEST(Sampler, OneShotEndsAtSampleEnd) {
  musian::Sampler sm(kRate);
  auto snap = snapWithDc(100);
  sm.trigger(1, 10);
  std::vector<float> l(256, 0.f), r(256, 0.f);
  sm.render(snap, l.data(), r.data(), 256);
  EXPECT_EQ(l[9], 0.f);
  EXPECT_NEAR(l[10], 0.5f, 1e-5f);
  EXPECT_NEAR(l[109], 0.5f, 1e-5f);
  EXPECT_EQ(l[110], 0.f);
  EXPECT_EQ(sm.activeVoices(), 0);
}

TEST(Sampler, UnknownChannelVoiceStops) {
  musian::Sampler sm(kRate);
  auto snap = snapWithDc(1000);
  sm.trigger(7, 0);  // no such channel
  std::vector<float> l(64, 0.f), r(64, 0.f);
  sm.render(snap, l.data(), r.data(), 64);
  for (float s : l) EXPECT_EQ(s, 0.f);
  EXPECT_EQ(sm.activeVoices(), 0);
}

TEST(Sampler, MuteRampsInsteadOfCutting) {
  musian::Sampler sm(kRate);
  auto snap = snapWithDc(kRate);
  sm.trigger(1, 0);
  std::vector<float> l(64, 0.f), r(64, 0.f);
  sm.render(snap, l.data(), r.data(), 64);
  EXPECT_NEAR(l.back(), 0.5f, 1e-4f);
  snap.channels[0].mute = true;
  std::vector<float> m(960, 0.f), mr(960, 0.f);
  sm.render(snap, m.data(), mr.data(), 960);
  EXPECT_GT(m[0], 0.45f);                 // no hard cut
  EXPECT_EQ(m[480], 0.f);                 // silent within 10 ms
  for (size_t i = 1; i < m.size(); ++i) EXPECT_LE(m[i], m[i - 1] + 1e-6f);
  snap.channels[0].mute = false;          // unmute ramps up again
  std::vector<float> u(960, 0.f), ur(960, 0.f);
  sm.render(snap, u.data(), ur.data(), 960);
  EXPECT_LT(u[0], 0.05f);
  EXPECT_NEAR(u[959], 0.5f, 1e-4f);
}

TEST(Sampler, RemovedChannelFadesFromPreviousSnapshot) {
  musian::Sampler sm(kRate);
  auto old = snapWithDc(kRate);
  sm.trigger(1, 0);
  std::vector<float> l(64, 0.f), r(64, 0.f);
  sm.render(old, l.data(), r.data(), 64);
  musian::PatternSnapshot empty;
  std::vector<float> f(960, 0.f), fr(960, 0.f);
  EXPECT_TRUE(sm.render(empty, f.data(), fr.data(), 240, &old));  // still fading
  EXPECT_FALSE(sm.render(empty, f.data() + 240, fr.data() + 240, 720, &old));
  EXPECT_GT(f[0], 0.45f);
  EXPECT_EQ(f[480], 0.f);
  for (size_t i = 1; i < f.size(); ++i) EXPECT_LE(f[i], f[i - 1] + 1e-6f);
  EXPECT_EQ(sm.activeVoices() + sm.releasingVoices(), 0);
}

TEST(Sampler, BufferSwapRescalesPosition) {
  musian::Sampler sm(kRate);
  auto snap = snapWithDc(1000);
  sm.trigger(1, 0);
  std::vector<float> l(500, 0.f), r(500, 0.f);
  sm.render(snap, l.data(), r.data(), 500);  // halfway
  auto longer = snapWithDc(2000);            // stretched to twice the length
  std::vector<float> m(2000, 0.f), mr(2000, 0.f);
  sm.render(longer, m.data(), mr.data(), 2000, &snap);
  EXPECT_NEAR(m[999], 0.5f, 1e-4f);  // continues from frame 1000 of 2000
  EXPECT_EQ(m[1000], 0.f);
}

// 522 BPM, 16 steps all on, 8 channels: voice cap holds and every steal
// finishes its fade within 10 ms (declick bound).
TEST(Sampler, StressAt522BpmHoldsCapAndDeclick) {
  musian::Sampler sm(kRate);
  musian::PatternSnapshot snap;
  for (int id = 1; id <= 8; ++id) {
    auto s = snapWithDc(kRate * 10);
    s.channels[0].id = id;
    snap.channels.push_back(s.channels[0]);
  }
  const int stepFrames = static_cast<int>(kRate * 60.0 / 522.0 / 4.0);  // ~1379
  float prev = 0.f;
  for (int step = 0; step < 16 * 8; ++step) {
    for (int id = 1; id <= 8; ++id) sm.trigger(id, 0);
    EXPECT_LE(sm.activeVoices(), musian::Sampler::kMaxVoices);
    std::vector<float> l(stepFrames, 0.f), r(stepFrames, 0.f);
    sm.render(snap, l.data(), r.data(), stepFrames);
    // Between onsets the output only changes by the fades of <= 8 stolen voices.
    for (int f = 1; f < stepFrames; ++f)
      EXPECT_LE(std::fabs(l[f] - l[f - 1]), 8 * 0.5f / 480.f + 1e-4f) << "step " << step;
    EXPECT_EQ(sm.releasingVoices(), 0);
    prev = l.back();
  }
  EXPECT_NEAR(prev, 32 * 0.5f, 0.05f);
}
