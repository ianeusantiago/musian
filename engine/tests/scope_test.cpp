#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <thread>
#include <vector>

#include "core/scope_tap.h"

// Visualizers (plan 31): signal taps, the Visualizador effect, load meters.
using musian::ScopeTap;

namespace {
constexpr int kRate = 48000;

// Frame p of the counting signal: left p, right -p.
void writeCount(ScopeTap& t, int64_t from, int n) {
  std::vector<float> l(static_cast<size_t>(n)), r(static_cast<size_t>(n));
  for (int f = 0; f < n; ++f) {
    l[static_cast<size_t>(f)] = static_cast<float>(from + f);
    r[static_cast<size_t>(f)] = -static_cast<float>(from + f);
  }
  t.write(l.data(), r.data(), n);
}
// The frames returned are the ones before `next`, in order and whole.
bool counts(const std::vector<float>& lr, int n, int64_t next) {
  for (int f = 0; f < n; ++f) {
    const float want = static_cast<float>(next - n + f);
    if (lr[static_cast<size_t>(f) * 2] != want || lr[static_cast<size_t>(f) * 2 + 1] != -want) return false;
  }
  return true;
}
}  // namespace

TEST(ScopeTap, FasterReaderGetsEachFrameOnce) {
  ScopeTap t(kRate);
  std::vector<float> lr(2048 * 2);
  int64_t pos = 0, written = 0, got = 0;
  EXPECT_EQ(t.read(&pos, lr.data(), 2048), 0);
  for (int k = 0; k < 500; ++k) {
    writeCount(t, written, 480);
    written += 480;
    for (int j = 0; j < 3; ++j) {
      const int n = t.read(&pos, lr.data(), 300);
      ASSERT_TRUE(counts(lr, n, pos));
      got += n;
    }
  }
  EXPECT_EQ(got, written);
  EXPECT_EQ(pos, written);
}

TEST(ScopeTap, SlowerReaderSkipsToWhatIsLeft) {
  ScopeTap t(kRate);
  std::vector<float> lr(2048 * 2);
  int64_t pos = 0, written = 0;
  while (written < 10 * kRate) {
    writeCount(t, written, 4096);
    written += 4096;
  }
  const int n = t.read(&pos, lr.data(), 2048);
  EXPECT_EQ(n, 2048);
  EXPECT_TRUE(counts(lr, n, pos));
  EXPECT_GT(pos - n, 0);                       // the start is gone
  EXPECT_LE(pos - n, written - 2 * kRate);     // 2 s are kept
}

TEST(ScopeTap, NewestFramesAndPositionsFromAnotherTap) {
  ScopeTap t(kRate);
  std::vector<float> lr(2048 * 2);
  int64_t pos = -1;
  EXPECT_EQ(t.read(&pos, lr.data(), 100), 0);
  EXPECT_EQ(pos, 0);
  writeCount(t, 0, 1000);
  pos = -1;
  EXPECT_EQ(t.read(&pos, lr.data(), 300), 300);
  EXPECT_EQ(pos, 1000);
  EXPECT_TRUE(counts(lr, 300, pos));
  pos = -1;
  EXPECT_EQ(t.read(&pos, lr.data(), 2048), 1000);  // all there is
  pos = 5000;  // ahead of this tap: starts over at the newest
  EXPECT_EQ(t.read(&pos, lr.data(), 200), 200);
  EXPECT_EQ(pos, 1000);
}

TEST(ScopeTap, SilenceAndInterleavedAdvanceToo) {
  ScopeTap t(kRate);
  const std::vector<float> x{1, 2, 3, 4};
  t.writeInterleaved(x.data(), 2);
  t.writeSilence(3);
  std::vector<float> lr(10, 9.f);
  int64_t pos = 0;
  EXPECT_EQ(t.read(&pos, lr.data(), 5), 5);
  EXPECT_EQ(lr, (std::vector<float>{1, 2, 3, 4, 0, 0, 0, 0, 0, 0}));
}

// An effect that blew up upstream: no NaN reaches a painter or a meter.
TEST(ScopeTap, NonFiniteReadsAsSilence) {
  ScopeTap t(kRate);
  const std::vector<float> x{std::nanf(""), 1.f, HUGE_VALF, -HUGE_VALF};
  t.writeInterleaved(x.data(), 2);
  std::vector<float> lr(4);
  int64_t pos = 0;
  EXPECT_EQ(t.read(&pos, lr.data(), 2), 2);
  EXPECT_EQ(lr, (std::vector<float>{0, 1, 0, 0}));
}

TEST(ScopeTap, NoTearingWhileWritten) {
  ScopeTap t(8000);  // small ring: the writer laps the reader all the time
  std::atomic<bool> done{false};
  std::thread w([&] {
    int64_t p = 0;
    // Under 2^24 every count is an exact float.
    for (int k = 0; p < (1 << 24) - 4096; ++k) {
      const int n = 1 + (k * 37) % 2000;
      writeCount(t, p, n);
      p += n;
    }
    done = true;
  });
  std::vector<float> lr(30000 * 2);
  int64_t pos = 0, last = 0, got = 0;
  bool ok = true;
  while (!done) {
    const int n = t.read(&pos, lr.data(), 30000);
    ok = ok && counts(lr, n, pos) && pos >= last;
    last = pos;
    got += n;
  }
  w.join();
  EXPECT_TRUE(ok);
  EXPECT_GT(got, 0);
}
