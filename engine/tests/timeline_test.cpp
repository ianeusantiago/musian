#include "core/mixer.h"
#include "core/timeline.h"

#include <gtest/gtest.h>

#include <cmath>
#include <limits>

using namespace musian;

namespace {
std::shared_ptr<const AudioBuffer> dc(float v, int64_t frames) {
  auto b = std::make_shared<AudioBuffer>();
  b->channels = 2;
  b->frames = frames;
  b->data.assign(2, std::vector<float>(static_cast<size_t>(frames), v));
  return b;
}
Clip clip(std::shared_ptr<const AudioBuffer> b, int64_t start, int64_t offset, int64_t length,
          float gain = 1.0f) {
  Clip c;
  c.id = 1;
  c.buffer = std::move(b);
  c.start = start;
  c.offset = offset;
  c.length = length;
  c.gain = gain;
  return c;
}
Track track(std::vector<Clip> clips) {
  Track t;
  t.id = 1;
  t.clips = std::move(clips);
  return t;
}
struct Out {
  std::vector<float> l, r;
  explicit Out(int n) : l(static_cast<size_t>(n), 9.f), r(static_cast<size_t>(n), 9.f) {}
};
}  // namespace

TEST(Timeline, ClipPlaysAtStart) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 1000), 100, 0, 1000)}));
  Out o(256);
  renderTimeline(s, 0, 256, o.l.data(), o.r.data());
  for (int i = 0; i < 100; ++i) EXPECT_EQ(o.l[i], 0.f) << i;
  for (int i = 100; i < 256; ++i) {
    EXPECT_FLOAT_EQ(o.l[i], 0.5f) << i;
    EXPECT_FLOAT_EQ(o.r[i], 0.5f) << i;
  }
}

TEST(Timeline, OffsetAndLength) {
  auto b = std::make_shared<AudioBuffer>();
  b->channels = 2;
  b->frames = 100;
  b->data.assign(2, std::vector<float>(100));
  for (int i = 0; i < 100; ++i) b->data[0][i] = b->data[1][i] = static_cast<float>(i);
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(b, 10, 20, 5)}));
  Out o(30);
  renderTimeline(s, 0, 30, o.l.data(), o.r.data());
  for (int i = 0; i < 30; ++i) {
    float expect = (i >= 10 && i < 15) ? static_cast<float>(20 + i - 10) : 0.f;
    EXPECT_FLOAT_EQ(o.l[i], expect) << i;
  }
}

TEST(Timeline, LengthBeyondBufferClamps) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(1.f, 10), 0, 5, 100)}));
  Out o(20);
  renderTimeline(s, 0, 20, o.l.data(), o.r.data());
  for (int i = 0; i < 5; ++i) EXPECT_FLOAT_EQ(o.l[i], 1.f);
  for (int i = 5; i < 20; ++i) EXPECT_EQ(o.l[i], 0.f);
}

TEST(Timeline, TwoTracksSum) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 64), 0, 0, 64)}));
  s.tracks.push_back(track({clip(dc(0.25f, 64), 0, 0, 64)}));
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_FLOAT_EQ(o.l[10], 0.75f);
  EXPECT_FLOAT_EQ(o.r[10], 0.75f);
}

TEST(Timeline, MuteSilences) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 64), 0, 0, 64)}));
  s.tracks[0].mute = true;
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_EQ(o.l[10], 0.f);
  EXPECT_EQ(o.r[10], 0.f);
}

TEST(Timeline, SoloIsolates) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 64), 0, 0, 64)}));
  s.tracks.push_back(track({clip(dc(0.25f, 64), 0, 0, 64)}));
  s.tracks[1].solo = true;
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_FLOAT_EQ(o.l[10], 0.25f);
}

TEST(Timeline, PanHardLeft) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 64), 0, 0, 64)}));
  s.tracks[0].pan = -1.f;
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_NEAR(o.l[10], 0.5f * std::sqrt(2.f), 1e-5);
  EXPECT_NEAR(o.r[10], 0.f, 1e-5);
}

TEST(Timeline, CenterPanUnity) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 64), 0, 0, 64)}));
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_NEAR(o.l[10], 0.5f, 1e-6);
  EXPECT_NEAR(o.r[10], 0.5f, 1e-6);
}

TEST(Timeline, GainVolumeMultiply) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(1.f, 64), 0, 0, 64, 0.5f)}));
  s.tracks[0].volume = 0.5f;
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  EXPECT_NEAR(o.l[3], 0.25f, 1e-6);
}

TEST(Timeline, SpansChunkBoundaries) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(0.5f, 2000), 300, 0, 1200)}));
  Out o(1500);
  renderTimeline(s, 100, 1500, o.l.data(), o.r.data());
  for (int i = 0; i < 1500; ++i) {
    int64_t t = 100 + i;
    float expect = (t >= 300 && t < 1500) ? 0.5f : 0.f;
    ASSERT_FLOAT_EQ(o.l[i], expect) << i;
  }
}

TEST(Timeline, ManyTracksNoNaN) {
  TimelineSnapshot s;
  auto b = dc(1.f, 128);
  for (int i = 0; i < 64; ++i) s.tracks.push_back(track({clip(b, 0, 0, 128)}));
  Out o(128);
  renderTimeline(s, 0, 128, o.l.data(), o.r.data());
  for (int i = 0; i < 128; ++i) {
    ASSERT_TRUE(std::isfinite(o.l[i]));
    EXPECT_FLOAT_EQ(o.l[i], 64.f);
  }
}

TEST(Timeline, NanSanitized) {
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(dc(std::numeric_limits<float>::quiet_NaN(), 64), 0, 0, 64)}));
  s.tracks.push_back(track({clip(dc(std::numeric_limits<float>::infinity(), 64), 0, 0, 64)}));
  Out o(64);
  renderTimeline(s, 0, 64, o.l.data(), o.r.data());
  for (int i = 0; i < 64; ++i) {
    EXPECT_EQ(o.l[i], 0.f);
    EXPECT_EQ(o.r[i], 0.f);
  }
}

TEST(Timeline, MismatchedChannelLengthsClamp) {
  auto b = std::make_shared<AudioBuffer>();
  b->channels = 2;
  b->frames = 100;
  b->data.push_back(std::vector<float>(100, 1.f));
  b->data.push_back(std::vector<float>(10, 1.f));
  TimelineSnapshot s;
  s.tracks.push_back(track({clip(b, 0, 0, 100)}));
  Out o(100);
  renderTimeline(s, 0, 100, o.l.data(), o.r.data());
  EXPECT_FLOAT_EQ(o.l[9], 1.f);
  EXPECT_EQ(o.l[10], 0.f);
  EXPECT_EQ(o.r[10], 0.f);
}

TEST(Timeline, PanClampedAndNanIsCenter) {
  auto b = dc(0.5f, 64);
  TimelineSnapshot s1, s2, s3;
  s1.tracks.push_back(track({clip(b, 0, 0, 64)}));
  s1.tracks[0].pan = 5.f;
  s2.tracks.push_back(track({clip(b, 0, 0, 64)}));
  s2.tracks[0].pan = 1.f;
  s3.tracks.push_back(track({clip(b, 0, 0, 64)}));
  s3.tracks[0].pan = std::numeric_limits<float>::quiet_NaN();
  Out a(64), c(64), n(64);
  renderTimeline(s1, 0, 64, a.l.data(), a.r.data());
  renderTimeline(s2, 0, 64, c.l.data(), c.r.data());
  renderTimeline(s3, 0, 64, n.l.data(), n.r.data());
  EXPECT_FLOAT_EQ(a.l[5], c.l[5]);
  EXPECT_FLOAT_EQ(a.r[5], c.r[5]);
  EXPECT_NEAR(n.l[5], 0.5f, 1e-6);
  EXPECT_NEAR(n.r[5], 0.5f, 1e-6);
}

TEST(Timeline, PatternClipRendersNoAudio) {
  TimelineSnapshot s;
  Track t;
  Clip c;
  c.pattern = 1;
  c.length = 1000;
  t.clips.push_back(c);
  s.tracks.push_back(t);
  std::vector<float> l(256, 1.f), r(256, 1.f);
  renderTimeline(s, 0, 256, l.data(), r.data());
  for (float x : l) ASSERT_EQ(x, 0.f);
}

TEST(Timeline, EveryInsertGetsItsOwnTrack) {
  constexpr int kBuses = Mixer::kInserts;
  TimelineSnapshot s;
  for (int i = 0; i < kBuses; ++i) {
    s.tracks.push_back(track({clip(dc(0.001f * static_cast<float>(i + 1), 100), 0, 0, 100)}));
    s.tracks.back().insert = i;
  }
  std::vector<std::vector<float>> l(kBuses, std::vector<float>(64)), r = l;
  std::vector<float*> pl, pr;
  for (int i = 0; i < kBuses; ++i) {
    pl.push_back(l[static_cast<size_t>(i)].data());
    pr.push_back(r[static_cast<size_t>(i)].data());
  }
  renderTimeline(s, 0, 64, pl.data(), pr.data(), kBuses);
  for (int i = 0; i < kBuses; ++i) {
    EXPECT_NEAR(l[static_cast<size_t>(i)][10], 0.001f * static_cast<float>(i + 1), 1e-6f) << "insert " << i;
    EXPECT_NEAR(r[static_cast<size_t>(i)][10], 0.001f * static_cast<float>(i + 1), 1e-6f) << "insert " << i;
  }
}
