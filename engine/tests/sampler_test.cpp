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
