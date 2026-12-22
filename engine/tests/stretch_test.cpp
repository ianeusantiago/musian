#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <memory>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "core/stretch_cache.h"
#include "core/stretcher.h"
#include "dr_wav.h"
#include "engine.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;


// Dominant frequency from zero crossings over the middle half of `x`.
double zeroCrossHz(const std::vector<float>& x) {
  const size_t a = x.size() / 4, b = x.size() * 3 / 4;
  int crossings = 0;
  for (size_t i = a + 1; i < b; ++i)
    if ((x[i - 1] < 0.f) != (x[i] < 0.f)) ++crossings;
  return crossings / 2.0 / (static_cast<double>(b - a) / kRate);
}

musian::AudioBuffer sine(int64_t frames, double hz) {
  musian::AudioBuffer b;
  b.channels = 2;
  b.frames = frames;
  b.data.assign(2, std::vector<float>(static_cast<size_t>(frames)));
  for (int64_t i = 0; i < frames; ++i)
    b.data[0][i] = b.data[1][i] = static_cast<float>(0.5 * std::sin(2 * kPi * hz * i / kRate));
  return b;
}

class StretchTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_stretch_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
  }
  void TearDown() override {
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  std::string wav(const std::string& name, const musian::AudioBuffer& b) {
    std::vector<float> data(static_cast<size_t>(b.frames * 2));
    for (int64_t i = 0; i < b.frames; ++i) {
      data[i * 2] = b.data[0][i];
      data[i * 2 + 1] = b.data[1][i];
    }
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav w;
    EXPECT_TRUE(drwav_init_file_write(&w, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&w, static_cast<drwav_uint64>(b.frames), data.data());
    drwav_uninit(&w);
    return path;
  }
  // Song-mode engine with one clip of `b` at frame 0.
  int loadClip(musian::Engine& e, const musian::AudioBuffer& b) {
    EXPECT_EQ(e.setSongMode(true), 0);
    const int t = e.addTrack();
    return e.loadClip(t, wav("clip.wav", b), 0);
  }
  fs::path dir_;
};

}  // namespace

TEST(Stretcher, StretchKeepsPitch) {
  const auto src = sine(kRate * 2, 1000.0);
  const double ratio = 100.0 / 120.0;  // original 100 BPM played at 120
  auto out = musian::stretchBuffer(src, ratio, kRate);
  ASSERT_TRUE(out);
  EXPECT_NEAR(static_cast<double>(out->frames), src.frames * ratio, src.frames * ratio * 0.01);
  ASSERT_EQ(out->channels, 2);
  EXPECT_NEAR(zeroCrossHz(out->data[0]), 1000.0, 20.0);
}

TEST_F(StretchTest, EngineClipLengthFollowsProjectBpm) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate * 2, 1000.0));
  ASSERT_GT(id, 0);
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);  // project BPM is 120
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate * 2 * 100.0 / 120.0, kRate * 2 * 0.01);
}

TEST_F(StretchTest, StretchOffPlaysOriginal) {
  musian::Engine e(kRate, nullptr);
  ASSERT_EQ(e.setStretchEnabled(false), 0);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(id), kRate);
  EXPECT_EQ(e.stretchJobsRun(), 0);
  // Turning it on stretches; off again returns the original immediately.
  ASSERT_EQ(e.setStretchEnabled(true), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_LT(e.clipLength(id), kRate);
  ASSERT_EQ(e.setStretchEnabled(false), 0);
  EXPECT_EQ(e.clipLength(id), kRate);
}

TEST_F(StretchTest, BpmChangeSwapsAfterWorker) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  e.pauseStretchWorker(true);
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  ASSERT_EQ(e.setBpm(150.0), 0);
  const uint64_t gen = e.stretchGeneration();
  // Still the old (original) buffer while the worker has not finished.
  EXPECT_EQ(e.clipLength(id), kRate);
  std::vector<float> out(512 * 2);
  e.play();
  e.renderOffline(out.data(), 512);  // renders the old buffer without waiting
  EXPECT_EQ(e.clipLength(id), kRate);
  e.pauseStretchWorker(false);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_GT(e.stretchGeneration(), gen);
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate * 120.0 / 150.0, kRate * 0.01);
  e.renderOffline(out.data(), 512);  // new buffer reaches the audio thread
  // Audio thread: no allocation by design — the swap is a snapshot publish
  // (pointer pop/push on SPSC queues); buffers are freed on the control thread.
}

TEST_F(StretchTest, CacheReusedWhenToggledBack) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  const int64_t stretched = e.clipLength(id);
  EXPECT_EQ(e.stretchJobsRun(), 1);
  ASSERT_EQ(e.setBpm(100.0), 0);  // ratio 1: original, no job
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(id), kRate);
  ASSERT_EQ(e.setBpm(120.0), 0);  // back: cache hit, applied at once
  EXPECT_EQ(e.clipLength(id), stretched);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), 1);
}

TEST_F(StretchTest, ChannelAndRegionAndValidation) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  EXPECT_EQ(e.setOriginalBpm(id, false, 5.0), -1);
  EXPECT_EQ(e.setOriginalBpm(id, false, 1000.0), -1);
  EXPECT_EQ(e.setOriginalBpm(9999, false, 100.0), musian::Engine::kUnknownTrack);
  EXPECT_EQ(e.setOriginalBpm(9999, true, 100.0), musian::Engine::kUnknownTrack);
  // A trimmed region is rescaled to the stretched buffer.
  ASSERT_EQ(e.setClipRegion(id, kRate / 4, kRate / 2), 0);
  ASSERT_EQ(e.setOriginalBpm(id, false, 60.0), 0);  // 60 -> 120: half length
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 4.0, kRate * 0.01);
  ASSERT_EQ(e.setOriginalBpm(id, false, 0.0), 0);  // unknown: original again
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2.0, 2.0);

  const int ch = e.addChannel(wav("ch.wav", sine(kRate / 2, 500.0)));
  ASSERT_GT(ch, 0);
  const int jobs = e.stretchJobsRun();
  EXPECT_EQ(e.setOriginalBpm(ch, true, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), jobs + 1);
}

TEST_F(StretchTest, CacheKeepsCurrentAndPreviousRatioOnly) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate / 2, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  for (double bpm : {110.0, 125.0, 140.0, 90.0, 130.0}) {
    ASSERT_EQ(e.setBpm(bpm), 0);
    ASSERT_TRUE(e.waitStretchIdle(20000));
    EXPECT_LE(e.stretchCachedForClip(id), 2);
  }
  EXPECT_EQ(e.stretchCachedForClip(id), 2);
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2 * 100.0 / 130.0, kRate * 0.01);
  const int jobs = e.stretchJobsRun();
  ASSERT_EQ(e.setBpm(90.0), 0);  // previous ratio: instant, no job
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2 * 100.0 / 90.0, kRate * 0.01);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), jobs);
}

// ---- Every ratio in use is kept (plan 22 review C1, I1).
namespace {
// `n` clips of one shared source (duplicates), one per bar of a step tempo map
// 120, 110, 100, ... BPM; original tempo 140.
std::vector<int> tempoZones(musian::Engine& e, int first, int n) {
  const int t = e.addTrack();
  std::vector<int> ids{first};
  std::vector<musian::TempoMap::Point> pts;
  for (int i = 0; i < n; ++i) {
    pts.push_back({384.0 * i, 120.0 - 10.0 * i, musian::TempoMap::kStep});
    if (i > 0) ids.push_back(e.duplicateClip(first, t, 0));
  }
  EXPECT_EQ(e.setTempoMap(pts.data(), n), 0);
  for (int i = 1; i < n; ++i) EXPECT_EQ(e.placeClipTicks(ids[static_cast<size_t>(i)], t, 384.0 * i, 0.0), 0);
  return ids;
}
}  // namespace

TEST_F(StretchTest, FiveStartTemposOfOneSourceSettleAndWorkerGoesIdle) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 140.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  const auto ids = tempoZones(e, id, 5);
  ASSERT_TRUE(e.waitStretchIdle(20000)) << "worker never idle, jobs " << e.stretchJobsRun();
  for (int i = 0; i < 5; ++i)
    EXPECT_NEAR(static_cast<double>(e.clipLength(ids[static_cast<size_t>(i)])), kRate * 140.0 / (120.0 - 10.0 * i),
                kRate * 0.01)
        << i;
  EXPECT_EQ(e.stretchCachedForClip(id), 5);
  EXPECT_EQ(e.stretchJobsRun(), 5);  // one job per ratio
}

TEST_F(StretchTest, EditingBackAndForthKeepsUnusedEntriesBounded) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate / 4, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 140.0), 0);
  const auto ids = tempoZones(e, id, 3);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  for (int round = 0; round < 12; ++round) {
    std::vector<musian::TempoMap::Point> pts;
    for (int i = 0; i < 3; ++i) pts.push_back({384.0 * i, 60.0 + 20.0 * i + round, musian::TempoMap::kStep});
    ASSERT_EQ(e.setTempoMap(pts.data(), 3), 0);
    ASSERT_TRUE(e.waitStretchIdle(20000)) << round;
    EXPECT_LE(e.stretchCachedForClip(id), 4) << round;  // 3 in use + 1 unused
  }
  // Clips removed: their ratios stop counting as in use.
  ASSERT_EQ(e.removeClip(ids[1]), 0);
  ASSERT_EQ(e.removeClip(ids[2]), 0);
  EXPECT_LE(e.stretchCachedForClip(id), 2);
}

TEST_F(StretchTest, StaleQueuedJobsAreDropped) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate / 4, 1000.0));
  e.pauseStretchWorker(true);
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  for (int bpm = 121; bpm < 150; ++bpm) ASSERT_EQ(e.setBpm(bpm), 0);  // a BPM drag
  e.pauseStretchWorker(false);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), 1);
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 4 * 100.0 / 149.0, kRate * 0.01);
}

TEST(StretchCache, UnusedEntriesStayWithinTheByteBudget) {
  const auto a = std::make_shared<const musian::AudioBuffer>(sine(4800, 1000.0));
  const auto b = std::make_shared<const musian::AudioBuffer>(sine(4800, 500.0));
  // Room for one unused entry (~9600 frames x 2 channels x 4 bytes), not two.
  musian::StretchCache cache(kRate, nullptr, 100000);
  cache.lookup(a, 2.0);
  cache.lookup(b, 2.0);
  ASSERT_TRUE(cache.waitIdle(20000));
  EXPECT_TRUE(cache.lookup(a, 2.0));  // in use: kept over the budget
  EXPECT_TRUE(cache.lookup(b, 2.0));
  cache.setInUse({{b, 2.0}});  // a is unused, within the budget
  EXPECT_EQ(cache.cachedFor(a.get()), 1);
  cache.setInUse({});  // b left last: a (older) goes
  EXPECT_EQ(cache.cachedFor(a.get()), 0);
  EXPECT_EQ(cache.cachedFor(b.get()), 1);
}

TEST_F(StretchTest, GenerationBumpsOnCacheHitAndOnRatioOne) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  const int t = e.addTrack();
  const musian::TempoMap::Point pts[2] = {{0, 120.0, musian::TempoMap::kStep}, {384, 60.0, musian::TempoMap::kStep}};
  ASSERT_EQ(e.setTempoMap(pts, 2), 0);
  ASSERT_EQ(e.placeClipTicks(id, t, 384.0, 0.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  ASSERT_NEAR(static_cast<double>(e.clipLength(id)), 2.0 * kRate, kRate * 0.01);
  uint64_t gen = e.stretchGeneration();
  ASSERT_EQ(e.placeClipTicks(id, t, 0.0, 0.0), 0);  // ratio 1: the source, no job
  EXPECT_EQ(e.clipLength(id), kRate);
  EXPECT_GT(e.stretchGeneration(), gen);
  gen = e.stretchGeneration();
  const int jobs = e.stretchJobsRun();
  ASSERT_EQ(e.placeClipTicks(id, t, 384.0, 0.0), 0);  // cache hit
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), 2.0 * kRate, kRate * 0.01);
  EXPECT_EQ(e.stretchJobsRun(), jobs);
  EXPECT_GT(e.stretchGeneration(), gen);
  gen = e.stretchGeneration();
  ASSERT_EQ(e.placeClipTicks(id, t, 480.0, 0.0), 0);  // same tempo: nothing swapped
  EXPECT_EQ(e.stretchGeneration(), gen);
}

// ---- Every edit leaves a clip with the ratio of its (new) start. 120 BPM up
// to bar 2 (frame 96000), 60 BPM from there; the loop is 120 BPM, so it plays
// at ratio 1 before and 2 after.
namespace {
constexpr int64_t kSlowZone = 96000;
void slowFromBarTwo(musian::Engine& e) {
  const musian::TempoMap::Point pts[2] = {{0, 120.0, musian::TempoMap::kStep}, {384, 60.0, musian::TempoMap::kStep}};
  ASSERT_EQ(e.setTempoMap(pts, 2), 0);
}
}  // namespace

TEST_F(StretchTest, EditDuplicateTakesTheRatioOfItsStart) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  slowFromBarTwo(e);
  const int t = e.addTrack();
  const int slow = e.duplicateClip(id, t, kSlowZone);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(slow)), 2.0 * kRate, kRate * 0.01);
  EXPECT_EQ(e.clipLength(id), kRate);
  // Ratio 1 and the cached ratio apply at once, without a job.
  const int jobs = e.stretchJobsRun();
  EXPECT_EQ(e.clipLength(e.duplicateClip(slow, t, 0)), kRate);
  EXPECT_NEAR(static_cast<double>(e.clipLength(e.duplicateClip(id, t, 2 * kSlowZone))), 2.0 * kRate, kRate * 0.01);
  EXPECT_EQ(e.stretchJobsRun(), jobs);
}

TEST_F(StretchTest, EditSplitRegionKeepsTheRatioOfEachPart) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  slowFromBarTwo(e);
  const int t = e.addTrack();
  ASSERT_EQ(e.moveClip(id, t, kSlowZone - kRate / 2), 0);
  // Split at the tempo change: the left half is trimmed, the right half is a
  // duplicate that starts in the slow zone (region in its own buffer's frames).
  const int right = e.duplicateClip(id, t, kSlowZone);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  ASSERT_EQ(e.setClipRegion(id, 0, kRate / 2), 0);
  ASSERT_EQ(e.setClipRegion(right, kRate, kRate - 480), 0);  // only fits the stretched buffer
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(id), kRate / 2);
  EXPECT_EQ(e.clipLength(right), kRate - 480);
}

TEST_F(StretchTest, EditAddTakesTheRatioOfItsStart) {
  musian::Engine e(kRate, nullptr);
  slowFromBarTwo(e);
  const int t = e.addTrack();
  const std::string path = wav("add.wav", sine(kRate, 1000.0));
  const int fast = e.loadClip(t, path, 0);
  const int slow = e.loadClip(t, path, kSlowZone);
  EXPECT_EQ(e.clipLength(slow), kRate);  // original tempo unknown: native speed
  ASSERT_EQ(e.setOriginalBpm(fast, false, 120.0), 0);
  ASSERT_EQ(e.setOriginalBpm(slow, false, 120.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(fast), kRate);
  EXPECT_NEAR(static_cast<double>(e.clipLength(slow)), 2.0 * kRate, kRate * 0.01);
}

TEST_F(StretchTest, EditMoveTakesTheRatioOfItsStart) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  slowFromBarTwo(e);
  const int t = e.addTrack();
  ASSERT_EQ(e.moveClip(id, t, kSlowZone), 0);  // to another track
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), 2.0 * kRate, kRate * 0.01);
  ASSERT_EQ(e.moveClip(id, t, 0), 0);  // on the same track
  EXPECT_EQ(e.clipLength(id), kRate);
}

TEST(StretchCache, PendingUntilDeliveredAndAFailedStretchIsNotPending) {
  const auto good = std::make_shared<const musian::AudioBuffer>(sine(4800, 1000.0));
  const auto bad = std::make_shared<const musian::AudioBuffer>();  // no frames: cannot be stretched
  std::atomic<bool> pendingInReady{false};
  musian::StretchCache* self = nullptr;
  musian::StretchCache cache(kRate, [&] { pendingInReady = self->pending({{good, 2.0}}); });
  self = &cache;
  cache.setPaused(true);
  cache.lookup(good, 2.0);
  cache.lookup(bad, 2.0);
  EXPECT_TRUE(cache.pending({{good, 2.0}}));
  EXPECT_TRUE(cache.pending({{bad, 2.0}}));
  EXPECT_FALSE(cache.pending({{good, 3.0}}));
  cache.setPaused(false);
  ASSERT_TRUE(cache.waitIdle(20000));
  EXPECT_TRUE(pendingInReady);  // the owner has not swapped it in yet
  EXPECT_FALSE(cache.pending({{good, 2.0}, {bad, 2.0}}));
  EXPECT_FALSE(cache.lookup(bad, 2.0));
}

namespace {
int waitExport(musian::Engine& e) {
  for (int i = 0; i < 30000 && e.exportState() == musian::ExportJob::kRunning; ++i)
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  return e.exportState();
}
}  // namespace

TEST_F(StretchTest, ExportWaitsForThePendingStretch) {
  const std::string out = (dir_ / "x.wav").string();
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(8 * kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  e.pauseStretchWorker(true);
  ASSERT_EQ(e.setBpm(90.0), 0);
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
  e.play();
  float pk = 0.f;
  std::vector<float> live(512 * 2);
  for (int i = 0; i < 50; ++i) {  // waiting: the live output and the control thread go on
    e.renderOffline(live.data(), 512);
    for (float x : live) pk = std::max(pk, std::fabs(x));
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
  EXPECT_GT(pk, 0.1f);
  EXPECT_EQ(e.exportState(), musian::ExportJob::kRunning);
  EXPECT_EQ(e.exportProgress(), 0.f);
  EXPECT_EQ(e.exportStart(out, 2, 2, 0, 1, false), -2);
  e.pauseStretchWorker(false);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  const auto w = wavtest::read(dir_ / "x.wav");
  ASSERT_EQ(w.floats.size() / 2, 512000u);
  // The same as an export with the stretch already there.
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  EXPECT_EQ(wavtest::read(dir_ / "x.wav").floats, w.floats);
}

TEST_F(StretchTest, WaitingExportCanBeCancelledAndDestroyed) {
  const std::string out = (dir_ / "x.wav").string();
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  e.pauseStretchWorker(true);
  ASSERT_EQ(e.setBpm(90.0), 0);
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
  EXPECT_EQ(e.exportCancel(), 0);
  EXPECT_EQ(e.exportState(), musian::ExportJob::kCancelled);
  EXPECT_FALSE(fs::exists(dir_ / "x.wav"));
  // PAT needs no timeline clip: it does not wait for this one.
  const int ch = e.addSynthChannel();
  ASSERT_GT(ch, 0);
  ASSERT_EQ(e.exportStart(out, 2, 2, 1, 1, false), 0);
  EXPECT_EQ(waitExport(e), musian::ExportJob::kDone);
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
}  // destroyed while waiting: no hang

TEST_F(StretchTest, EditsDuringAnExportDoNotReachIt) {
  const std::string out = (dir_ / "x.wav").string();
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(60 * kRate, 1000.0));
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  const auto ref = wavtest::read(dir_ / "x.wav").floats;
  ASSERT_EQ(e.exportStart(out, 2, 2, 0, 1, false), 0);
  while (e.exportState() == musian::ExportJob::kRunning && e.exportProgress() <= 0.f) std::this_thread::yield();
  ASSERT_EQ(e.removeClip(id), 0);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  EXPECT_TRUE(wavtest::read(dir_ / "x.wav").floats == ref);
  e.play();
  std::vector<float> live(4800 * 2);
  e.renderOffline(live.data(), 4800);  // adopted now
  for (float x : live) ASSERT_EQ(x, 0.f);
}
