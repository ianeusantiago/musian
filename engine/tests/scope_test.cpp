#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "core/mixer.h"
#include "core/scope_tap.h"
#include "engine.h"
#include "fx/fx_factory.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "test_dir.h"
#include "wav_test_util.h"

// Visualizers (plan 31): signal taps, the Visualizador effect, load meters.
using musian::Engine;
using musian::kFloorDb;
using musian::Mixer;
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

// The writer goes over a part of the block while it is copied: read again.
TEST(ScopeTap, LappedReadIsMadeAgain) {
  for (int blocks : {1, 2, 3, 20}) {
    SCOPED_TRACE(blocks);
    ScopeTap t(8000);
    int64_t written = 0;
    const auto write = [&](int n) {
      for (int k = 0; k < n; ++k, written += 4096) writeCount(t, written, 4096);
    };
    write(30);
    int laps = 3;
    t.afterCopyForTest = [&] {
      if (laps-- > 0) write(blocks);
    };
    std::vector<float> lr(30000 * 2);
    int64_t pos = 0;
    const int n = t.read(&pos, lr.data(), 30000);
    EXPECT_GT(n, 0);
    EXPECT_TRUE(counts(lr, n, pos));
    if (blocks > 1) EXPECT_LT(laps, 2);  // one block fits in the room kept free
    // Lapped on every try: nothing rather than a torn block.
    t.afterCopyForTest = [&] { write(20); };
    pos = 0;
    EXPECT_EQ(t.read(&pos, lr.data(), 30000), 0);
  }
}

TEST(ScopeTap, SpliceWhileTheStateIsReadHidesNoOther) {
  ScopeTap t(8000);
  int64_t clock = 0, written = 0;
  const auto write = [&](int skipped) {
    clock += skipped;
    t.at(clock, 100);
    writeCount(t, written, 100);
    clock += 100;
    written += 100;
  };
  write(0);
  write(50);  // a splice at 100
  bool once = true;
  t.afterHeadForTest = [&] {
    if (!once) return;
    once = false;
    write(50);  // another at 200, before the splices are looked at
  };
  const ScopeTap::State s = t.state();
  // All of one moment: both splices and the frames after them.
  EXPECT_EQ(s.head, 300);
  EXPECT_EQ(s.splice, 200);
  EXPECT_EQ(s.splices, 2);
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
  // Always the oldest frames: the writer is about to write over them.
  std::vector<float> lr(30000 * 2);
  int64_t last = 0, got = 0;
  bool ok = true;
  while (!done) {
    int64_t pos = 0;
    const int n = t.read(&pos, lr.data(), 30000);
    if (n == 0) continue;
    ok = ok && counts(lr, n, pos) && pos >= last;
    last = pos;
    got += n;
  }
  w.join();
  EXPECT_TRUE(ok);
  EXPECT_GT(got, 0);
}

// ---- Taps in the mixer ---------------------------------------------------

namespace {
constexpr int kFilter = 1, kUtility = 16, kVisualizer = 17;
const auto kNoWait = [] {};

using Src = std::function<void(Mixer&, int64_t pos, int n)>;
float wave(int64_t f, double hz = 330.0) {
  return static_cast<float>(0.4 * std::sin(2 * 3.14159265358979323846 * hz * static_cast<double>(f) / kRate));
}
// A sound that stops for a while every second, so the insert goes idle.
Src pulse(int insert) {
  return [insert](Mixer& m, int64_t pos, int n) {
    for (int f = 0; f < n; ++f) {
      if ((pos + f) % kRate >= kRate / 2) continue;
      m.busL(insert)[f] += wave(pos + f);
      m.busR(insert)[f] += wave(pos + f, 470.0);
    }
  };
}
struct Rig {
  std::unique_ptr<Mixer> m = std::make_unique<Mixer>(kRate);
  int64_t pos = 0;
  std::vector<float> out, bus;  // everything put out; of insert `watch` too
  int watch = 1;
  void run(int64_t frames, const Src& src, const std::function<void(int64_t)>& edit = {}, int block = 0) {
    std::vector<float> lr(Mixer::kMaxBlock * 2);
    for (const int64_t end = pos + frames; pos < end;) {
      const int n = static_cast<int>(std::min<int64_t>(block ? block : 1 + (pos * 7919) % 700, end - pos));
      if (edit) edit(pos);
      m->clear(n);
      src(*m, pos, n);
      m->process(n, 0.8f, nullptr, nullptr, lr.data(), nullptr, nullptr);
      out.insert(out.end(), lr.begin(), lr.begin() + n * 2);
      for (int f = 0; f < n; ++f) {
        bus.push_back(m->busL(watch)[f]);
        bus.push_back(m->busR(watch)[f]);
      }
      pos += n;
    }
  }
  std::vector<float> tapped(int insert, int slot) {
    musian::ScopeSource* s = m->scopeSource(insert, slot);
    if (!s) return {};
    std::vector<float> all(1 << 18);
    int64_t p = 0;
    all.resize(static_cast<size_t>(s->tap.read(&p, all.data(), 1 << 17)) * 2);
    return all;
  }
};
void expectSame(const std::vector<float>& a, const std::vector<float>& b) {
  ASSERT_EQ(a.size(), b.size());
  for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << "sample " << i;
}
bool sameBits(const std::vector<float>& a, const std::vector<float>& b) {
  return a.size() == b.size() && std::memcmp(a.data(), b.data(), a.size() * sizeof(float)) == 0;
}
}  // namespace

TEST(ScopeMixer, InsertTapIsWhatTheInsertPutsOut) {
  Rig r;
  r.watch = 5;
  r.m->setVolume(5, 0.6f);
  r.m->setPan(5, 0.3f);
  r.m->setDelay(5, 40.f);
  r.m->setFx(5, 0, kFilter);
  r.m->setSend(5, 9, 0.5f, false);  // pre-fader send: not what the tap shows
  r.m->setSendPre(5, 9, true);
  ASSERT_EQ(r.m->watchScope(5, -1, true, kNoWait), 0);
  ASSERT_EQ(r.m->watchScope(0, -1, true, kNoWait), 0);
  r.run(2 * kRate, pulse(5));
  expectSame(r.tapped(5, -1), r.bus);
  expectSame(r.tapped(0, -1), r.out);
}

TEST(ScopeMixer, IdleInsertStillTellsTheTime) {
  Rig r;
  ASSERT_EQ(r.m->watchScope(1, -1, true, kNoWait), 0);
  r.m->setFx(1, 3, kVisualizer);
  ASSERT_EQ(r.m->watchScope(1, 3, true, kNoWait), 0);
  r.run(2 * kRate, pulse(1));
  Rig bare;  // insert 1 is skipped as often as without the effect
  bare.run(2 * kRate, pulse(1));
  EXPECT_EQ(r.m->idleSkippedForTest(), bare.m->idleSkippedForTest());
  EXPECT_EQ(r.tapped(1, -1).size(), r.out.size());
  EXPECT_EQ(r.tapped(1, 3).size(), r.out.size());
  Rig all;  // the same without skipping
  all.m->setIdleSkipForTest(false);
  all.m->watchScope(1, -1, true, kNoWait);
  all.run(2 * kRate, pulse(1));
  expectSame(r.tapped(1, -1), all.tapped(1, -1));
}

TEST(ScopeMixer, VisualizerShowsItsPointOfTheChainAndMovesWithIt) {
  const auto chain = [](Rig& r) {
    r.m->setFx(1, 0, kUtility);
    r.m->setFxParam(1, 0, 0, 0.6f);
    r.m->setFx(1, 2, kUtility);
    r.m->setFxParam(1, 2, 0, 0.3f);
  };
  // What the chain holds before slot 2 and after it, from inserts cut there.
  Rig before, after;
  chain(before);
  chain(after);
  before.m->setFxEnabled(1, 2, false);
  before.run(kRate, pulse(1));
  after.run(kRate, pulse(1));
  for (int to : {1, 2}) {
    Rig r;
    chain(r);
    r.m->setVolume(1, 0.f);  // the fader comes later
    r.m->setFx(1, 1, kVisualizer);
    ASSERT_EQ(r.m->watchScope(1, 1, true, kNoWait), 0);
    if (to != 1) {
      ASSERT_EQ(r.m->moveFx(1, 1, to), 0);
      EXPECT_EQ(r.m->scopeSource(1, 1), nullptr);
    }
    r.run(kRate, pulse(1));
    expectSame(r.tapped(1, to), to == 1 ? before.bus : after.bus);
  }
}

TEST(ScopeMixer, VisualizerKeepsEveryBit) {
  // Edits land while the insert sounds, fades and rests.
  const auto play = [](bool with, bool watched) {
    Rig r;
    r.m->setPhaseInvert(1, true);
    r.m->setFx(1, 0, kUtility);
    r.m->setFxEnabled(1, 0, false);
    r.m->setSend(1, 2, 0.7f, false);
    if (watched) r.m->watchScope(1, -1, true, kNoWait);
    int step = 0;
    r.run(4 * kRate, pulse(1), [&](int64_t pos) {
      if (!with || pos < step * 5000) return;
      switch (step++ % 8) {
        case 0: r.m->setFx(1, 4, kVisualizer); break;
        case 1:
          if (watched) EXPECT_EQ(r.m->watchScope(1, 4, true, kNoWait), 0);
          break;
        case 2: r.m->setFxMix(1, 4, 0.4f); break;
        case 3: r.m->setFxEnabled(1, 4, false); break;
        case 4: r.m->setFxEnabled(1, 4, true); break;
        case 5: r.m->moveFx(1, 4, 7); break;
        case 6: r.m->moveFx(1, 7, 4); break;
        case 7: r.m->setFx(1, 4, 0); break;
      }
    });
    r.out.insert(r.out.end(), r.bus.begin(), r.bus.end());
    return r.out;
  };
  const auto plain = play(false, false);
  EXPECT_TRUE(sameBits(plain, play(true, false)));
  EXPECT_TRUE(sameBits(plain, play(true, true)));
}

// Where the insert's meter is: mute silences the tap, another's solo does not.
TEST(ScopeMixer, MuteSilencesATapAndAnotherSoloDoesNot) {
  Rig r;
  const auto on = [](Mixer& m, int64_t, int n) {
    for (int f = 0; f < n; ++f) m.busL(1)[f] = m.busR(1)[f] = 0.25f;
  };
  ASSERT_EQ(r.m->watchScope(1, -1, true, kNoWait), 0);
  const auto last = [&] {
    r.run(4800, on);
    return r.tapped(1, -1).back();
  };
  EXPECT_EQ(last(), 0.25f);
  r.m->setMute(1, true);
  EXPECT_EQ(last(), 0.f);
  r.m->setMute(1, false);
  r.m->setSolo(2, true);
  EXPECT_EQ(last(), 0.25f);
  EXPECT_EQ(r.out.back(), 0.f);
}

TEST(ScopeMixer, WatchersAreCountedAndLimited) {
  Mixer m(kRate);
  EXPECT_EQ(m.watchScope(65, -1, true, kNoWait), -1);
  EXPECT_EQ(m.watchScope(1, -2, true, kNoWait), -1);
  EXPECT_EQ(m.watchScope(1, 0, true, kNoWait), -1);  // empty slot
  m.setFx(1, 0, kFilter);
  EXPECT_EQ(m.watchScope(1, 0, true, kNoWait), -1);  // nothing to watch in it
  EXPECT_EQ(m.watchScope(1, -1, false, kNoWait), -1);
  for (int i = 0; i < Mixer::kMaxInsertTaps; ++i) EXPECT_EQ(m.watchScope(i, -1, true, kNoWait), 0);
  EXPECT_EQ(m.watchScope(1, -1, true, kNoWait), 0);  // again: the same tap
  EXPECT_EQ(m.watchScope(9, -1, true, kNoWait), -2);
  EXPECT_EQ(m.watchScope(1, -1, false, kNoWait), 0);
  EXPECT_NE(m.scopeSource(1, -1), nullptr);
  EXPECT_EQ(m.watchScope(1, -1, false, kNoWait), 0);
  EXPECT_EQ(m.scopeSource(1, -1), nullptr);
  EXPECT_EQ(m.watchScope(9, -1, true, kNoWait), 0);
  for (int k = 0; k <= Mixer::kMaxFxTaps; ++k) {
    m.setFx(2, k, kVisualizer);
    EXPECT_EQ(m.watchScope(2, k, true, kNoWait), k < Mixer::kMaxFxTaps ? 0 : -2);
  }
  // Replaced by another visualizer (a project opened): not watched any more.
  m.setFx(2, 0, kVisualizer);
  EXPECT_EQ(m.scopeSource(2, 0), nullptr);
  EXPECT_EQ(m.watchScope(2, 0, true, kNoWait), 0);
  m.setFx(2, 0, 0);
  EXPECT_EQ(m.watchScope(2, 0, false, kNoWait), -1);
}

TEST(Visualizer, ParamsAndDefaults) {
  EXPECT_EQ(musian::fxParamCount(kVisualizer), 8);
  const auto e = musian::makeEffect(kVisualizer, kRate);
  ASSERT_NE(e, nullptr);
  EXPECT_EQ(e->type(), kVisualizer);
  EXPECT_EQ(e->paramCount(), 8);
  EXPECT_LE(e->paramCount(), musian::Effect::kMaxParams);
  EXPECT_NEAR(5.0 * std::pow(400.0, e->param(1)), 20.0, 0.001);
  const float want[] = {0, e->param(1), 1, 0.5f, 0, 1, 0.5f, 0};
  for (int k = 0; k < 8; ++k) EXPECT_EQ(e->param(k), want[k]) << k;
}

// ---- Through the engine --------------------------------------------------

namespace {
namespace fs = std::filesystem;
int64_t gNow = 0;
int64_t fakeNow() { return gNow; }

std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
// One sine of `db` dBFS on a track that goes to `insert`.
int sineTrack(Engine& e, int insert, double hz, double db, int seconds) {
  const fs::path p = processTempDir() / ("sine" + std::to_string(insert) + ".wav");
  std::vector<float> x(static_cast<size_t>(seconds) * kRate);
  for (size_t f = 0; f < x.size(); ++f)
    x[f] = static_cast<float>(std::pow(10.0, db / 20) * std::sin(2 * 3.14159265358979323846 * hz * static_cast<double>(f) / kRate));
  musian::WavWriter w;
  EXPECT_TRUE(w.open(p, kRate, 2, musian::WavWriter::kFloat32));
  EXPECT_TRUE(w.write(x.data(), x.data(), static_cast<int>(x.size())));
  EXPECT_TRUE(w.finish());
  const int t = e.addTrack();
  EXPECT_GT(e.loadClip(t, u8(p), 0), 0);
  EXPECT_EQ(e.routeTrack(t, insert), 0);
  e.setSongMode(true);
  return t;
}
std::vector<float> render(Engine& e, int frames, int block = 480) {
  std::vector<float> out(static_cast<size_t>(frames) * 2);
  for (int f = 0; f < frames; f += block) e.renderOffline(out.data() + f * 2, std::min(block, frames - f));
  return out;
}
int waitDone(Engine& e) {
  for (int k = 0; k < 30000 && e.exportState() == musian::ExportJob::kRunning; ++k)
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  return e.exportState();
}
}  // namespace

TEST(ScopeEngine, ReadsTheTruthOnMasterAndInsert) {
  Engine e(kRate, nullptr);
  sineTrack(e, 3, 1000, -23, 8);
  ASSERT_EQ(e.scopeWatch(0, -1, true), 0);
  ASSERT_EQ(e.scopeWatch(3, -1, true), 0);
  e.play();
  std::vector<float> db(256);
  for (int insert : {0, 3}) {
    for (int k = 0; k < 4; ++k) {
      render(e, kRate);
      musian::LoudnessMeter::Values v;
      for (int i : {0, 3}) ASSERT_EQ(e.loudness(i, -1, &v), 1);
    }
    musian::LoudnessMeter::Values v;
    ASSERT_EQ(e.loudness(insert, -1, &v), 1);
    EXPECT_NEAR(v.integrated, -23.0, 0.1);
    EXPECT_NEAR(v.shortTerm, -23.0, 0.1);
    if (insert == 0) {
      ASSERT_EQ(e.scopeSpectrum(insert, -1, db.data(), 256, 4096), 256);
      EXPECT_NEAR(*std::max_element(db.begin(), db.end()), -23.0, 0.1);
    }
  }
}

TEST(ScopeEngine, PanLawIsHeardByTheTaps) {
  for (const int law : {0, 1}) {
    SCOPED_TRACE(law);
    Engine e(kRate, nullptr);
    ASSERT_EQ(e.setPanLaw(law), 0);
    const int t = sineTrack(e, 2, 1000, -20, 4);
    e.setTrackPan(t, 0.5f);
    for (int i : {0, 2}) ASSERT_EQ(e.scopeWatch(i, -1, true), 0);
    e.play();
    render(e, kRate);
    const double a = 1.5 * 3.14159265358979323846 / 4, r2 = std::sqrt(2.0);
    const double gain[2] = {law ? 0.5 : r2 * std::cos(a), law ? 1.5 : r2 * std::sin(a)};
    for (int i : {0, 2}) {
      musian::LoudnessMeter::Values v;
      ASSERT_EQ(e.loudness(i, -1, &v), 1);
      for (int c : {0, 1}) EXPECT_NEAR(v.peak[c], -20 + 20 * std::log10(gain[c]), 0.05) << i << c;
    }
  }
}

// A key played now is seen as a note of the pattern is: in the views and the
// load, through the channel's pan and the pan law.
TEST(ScopeEngine, LiveNotesAreSeenMeasuredAndPanned) {
  for (const int law : {0, 1}) {
    SCOPED_TRACE(law);
    Engine e(kRate, nullptr);
    ASSERT_EQ(e.setPanLaw(law), 0);
    const int ch = e.addInstrumentChannel(musian::Instrument::kTriOsc);
    ASSERT_GT(ch, 0);
    ASSERT_EQ(e.setChannelPan(ch, 0.5f), 0);
    ASSERT_EQ(e.routeChannel(ch, 2), 0);
    for (int i : {0, 2}) ASSERT_EQ(e.scopeWatch(i, -1, true), 0);
    e.setCpuDetail(true);
    ASSERT_EQ(e.liveNoteOn(ch, 60, 1.f), 0);
    render(e, 2 * kRate);
    const double a = 1.5 * 3.14159265358979323846 / 4;
    const double ratio = law ? 3.0 : std::sin(a) / std::cos(a);
    for (int i : {0, 2}) {
      musian::LoudnessMeter::Values v;
      ASSERT_EQ(e.loudness(i, -1, &v), 1);
      EXPECT_GT(v.peak[0], -60.0);
      EXPECT_NEAR(v.peak[1] - v.peak[0], 20 * std::log10(ratio), 0.05) << i;
    }
    bool channel = false;
    for (const auto& it : e.cpuItems()) channel = channel || (it.kind == Engine::LoadItem::kChannel && it.id == ch && it.load > 0.f);
    EXPECT_TRUE(channel);
  }
}

// A pause and a jump are part of the sound: the views go on without a gap, and
// the loudness of the song stays what it is.
TEST(ScopeEngine, PausesAndJumpsLeaveNoGap) {
  Engine e(kRate, nullptr);
  sineTrack(e, 1, 1000, -20, 20);
  ASSERT_EQ(e.scopeWatch(1, -1, true), 0);
  int64_t pos = 0, got = 0;
  std::vector<float> lr(4096 * 2);
  const auto sound = [&](int frames) {
    for (int f = 0; f < frames; f += 2400) {
      render(e, 2400);
      for (int n; (n = e.scopeRead(1, -1, &pos, lr.data(), 4096)) > 0;) got += n;
      musian::LoudnessMeter::Values v;
      ASSERT_EQ(e.loudness(1, -1, &v), 1);
    }
  };
  e.play();
  sound(2 * kRate);
  const int64_t at = e.position();
  e.pause();
  sound(kRate);
  EXPECT_EQ(e.position(), at);
  e.play();
  sound(kRate);
  e.seek(10 * kRate);
  sound(2 * kRate);
  EXPECT_EQ(e.position(), 12 * kRate);
  EXPECT_EQ(got, 6 * kRate);
  musian::LoudnessMeter::Values v;
  ASSERT_EQ(e.loudness(1, -1, &v), 1);
  EXPECT_NEAR(v.momentary, -20.0, 0.1);
  EXPECT_NEAR(v.integrated, -20.0, 0.4);  // blocks at the edges are partly silent
}

TEST(ScopeEngine, ViewsRestWhenNothingIsRendered) {
  gNow = 0;
  Engine e(kRate, nullptr);
  e.setClockForTest(fakeNow);
  sineTrack(e, 1, 1000, -20, 20);
  std::vector<float> db(64, 5.f), lr(2000);
  musian::LoudnessMeter::Values v;
  int64_t pos = -1;
  ASSERT_EQ(e.scopeWatch(1, -1, true), 0);
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 0);  // no device yet
  EXPECT_EQ(db[30], kFloorDb);
  EXPECT_EQ(e.scopeRead(1, -1, &pos, lr.data(), 1000), 0);
  EXPECT_EQ(e.loudness(1, -1, &v), 0);
  e.play();
  render(e, kRate);
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 64);
  EXPECT_EQ(e.loudness(1, -1, &v), 1);
  EXPECT_NEAR(v.momentary, -20.0, 0.1);
  gNow += 249'000'000;
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 64);
  gNow += 2'000'000;  // 251 ms without a new frame
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 0);
  EXPECT_EQ(*std::max_element(db.begin(), db.end()), kFloorDb);
  pos = -1;
  EXPECT_EQ(e.scopeRead(1, -1, &pos, lr.data(), 1000), 0);
  EXPECT_EQ(e.loudness(1, -1, &v), 0);
  EXPECT_EQ(v.momentary, kFloorDb);
  EXPECT_EQ(v.peak[0], kFloorDb);
  EXPECT_NEAR(v.integrated, -20.0, 0.1);
  EXPECT_NEAR(v.truePeak, -20.0, 0.1);
  render(e, 480);  // and goes on with the sound
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 64);
  EXPECT_EQ(e.loudness(1, -1, &v), 1);
}

TEST(ScopeEngine, BypassedVisualizerRests) {
  gNow = 0;
  Engine e(kRate, nullptr);
  e.setClockForTest(fakeNow);
  sineTrack(e, 1, 1000, -20, 20);
  e.fxSet(1, 0, kVisualizer);
  ASSERT_EQ(e.scopeWatch(1, 0, true), 0);
  std::vector<float> db(64);
  e.play();
  render(e, 4800);
  EXPECT_EQ(e.scopeSpectrum(1, 0, db.data(), 64, 2048), 64);
  for (int how : {0, 1}) {
    how == 0 ? e.fxEnable(1, 0, false) : e.fxSlotsEnable(1, false);
    render(e, 14400);  // not looked at meanwhile
    EXPECT_EQ(e.scopeSpectrum(1, 0, db.data(), 64, 2048), 0);
    how == 0 ? e.fxEnable(1, 0, true) : e.fxSlotsEnable(1, true);
    render(e, 4800);
    EXPECT_EQ(e.scopeSpectrum(1, 0, db.data(), 64, 2048), 64);
  }
}

// The first look comes long after the sound stopped.
TEST(ScopeEngine, OldSoundIsNotLive) {
  gNow = 0;
  Engine e(kRate, nullptr);
  e.setClockForTest(fakeNow);
  sineTrack(e, 1, 1000, -20, 20);
  e.scopeWatch(1, -1, true);
  e.play();
  render(e, kRate);
  gNow += 10'000'000'000;
  std::vector<float> db(64);
  musian::LoudnessMeter::Values v;
  EXPECT_EQ(e.scopeSpectrum(1, -1, db.data(), 64, 2048), 0);
  EXPECT_EQ(e.loudness(1, -1, &v), 0);
  EXPECT_NEAR(v.integrated, -20.0, 0.1);
}

// A tap that stood still joins two moments that never followed each other.
TEST(ScopeEngine, TruePeakSurvivesSplicesAndHoles) {
  for (int how : {0, 1, 2, 3}) {
    SCOPED_TRACE(how);
    float worst = kFloorDb;
    for (int phase = 0; phase < 8; ++phase) {
      Engine e(kRate, nullptr);
      sineTrack(e, 1, 110, -6.02, 20);
      e.fxSet(1, 0, kVisualizer);
      ASSERT_EQ(e.scopeWatch(1, 0, true), 0);
      e.play();
      render(e, 9600 + phase * 55);
      musian::LoudnessMeter::Values v;
      ASSERT_GE(e.loudness(1, 0, &v), 0);
      const auto bypass = [&](int frames) {
        e.fxEnable(1, 0, false);
        render(e, frames);
        e.fxEnable(1, 0, true);
        render(e, 4800);
      };
      if (how == 0) e.loudnessReset(1, 0);
      if (how == 1) bypass(4800 + 218);
      if (how == 2) {  // twice between two looks
        bypass(4800 + 218);
        bypass(4800 + 109);
      }
      if (how == 3) render(e, 4 * kRate + 218);  // read too late
      render(e, 4800);
      ASSERT_GE(e.loudness(1, 0, &v), 0);
      worst = std::max(worst, v.truePeak);
    }
    EXPECT_NEAR(worst, -6.02, 0.1);
  }
}

TEST(ScopeEngine, LoudnessResetStartsOver) {
  Engine e(kRate, nullptr);
  const int t = sineTrack(e, 1, 1000, -10, 20);
  e.scopeWatch(1, -1, true);
  e.play();
  render(e, kRate);
  e.setTrackVolume(t, 0.1f);
  render(e, kRate);
  EXPECT_EQ(e.loudnessReset(1, -1), 0);  // what was not measured yet is dropped too
  render(e, kRate);
  musian::LoudnessMeter::Values v;
  EXPECT_EQ(e.loudness(1, -1, &v), 1);
  EXPECT_NEAR(v.truePeak, -30.0, 0.1);
  EXPECT_NEAR(v.integrated, -30.0, 0.1);
  EXPECT_EQ(e.loudnessReset(1, -1), 0);
  EXPECT_EQ(e.loudness(1, -1, &v), 1);
  EXPECT_NEAR(v.momentary, -30.0, 0.1);  // Reiniciar only starts the held ones over
}

TEST(ScopeEngine, WatchingChangesNoOutputAndNoExport) {
  const auto run = [](bool watch, const char* name) {
    Engine e(kRate, nullptr);
    sineTrack(e, 1, 440, -12, 2);
    e.fxSet(1, 0, 11);  // chorus: free-running state
    if (watch) {
      e.fxSet(1, 1, kVisualizer);
      EXPECT_EQ(e.scopeWatch(0, -1, true), 0);
      EXPECT_EQ(e.scopeWatch(1, -1, true), 0);
      EXPECT_EQ(e.scopeWatch(1, 1, true), 0);
    }
    e.play();
    auto out = render(e, 20000);
    int64_t before = -1, after = 0;
    std::vector<float> lr(200);
    if (watch) e.scopeRead(1, 1, &before, lr.data(), 100);
    const fs::path p = processTempDir() / name;
    EXPECT_EQ(e.exportStart(u8(p), 2, 2, 0, 0, false), 0);
    EXPECT_EQ(waitDone(e), musian::ExportJob::kDone);
    if (watch) {  // the export is never shown
      after = before;
      EXPECT_EQ(e.scopeRead(1, 1, &after, lr.data(), 100), 0);
      EXPECT_EQ(before, 20000);
      EXPECT_EQ(after, 20000);
    }
    const auto file = wavtest::read(p).floats;
    EXPECT_GT(file.size(), 0u);
    out.insert(out.end(), file.begin(), file.end());
    const auto more = render(e, 20000);
    out.insert(out.end(), more.begin(), more.end());
    return out;
  };
  EXPECT_TRUE(sameBits(run(false, "plain.wav"), run(true, "watched.wav")));
}

// Watch, move, replace and read against a running renderer and exports.
TEST(ScopeEngine, WatchAndReplaceWhileRendering) {
  Engine e(kRate, nullptr);
  sineTrack(e, 1, 440, -12, 1);
  e.setLoop(0, kRate, true);
  e.play();
  std::atomic<bool> stop{false};
  std::thread audio([&] {
    std::vector<float> out(512 * 2);
    while (!stop) {
      e.renderOffline(out.data(), 512);
      std::this_thread::yield();
    }
  });
  std::vector<float> lr(8192), db(64);
  musian::LoudnessMeter::Values v;
  const fs::path p = processTempDir() / "busy.wav";
  for (int k = 0; k < 300; ++k) {
    EXPECT_EQ(e.fxSet(1, 0, kVisualizer), 0);
    EXPECT_EQ(e.scopeWatch(1, 0, true), 0);
    EXPECT_EQ(e.scopeWatch(1, -1, true), 0);
    int64_t pos = 0;
    EXPECT_GE(e.scopeRead(1, 0, &pos, lr.data(), 4096), 0);
    EXPECT_EQ(e.fxMove(1, 0, 5), 0);
    EXPECT_GE(e.scopeSpectrum(1, 5, db.data(), 64, 2048), 0);
    EXPECT_GE(e.loudness(1, -1, &v), 0);
    if (k % 100 == 50) EXPECT_EQ(e.exportStart(u8(p), 2, 2, 0, 1, false), 0);
    if (k % 2 == 0) EXPECT_EQ(e.scopeWatch(1, 5, false), 0);
    EXPECT_EQ(e.scopeWatch(1, -1, false), 0);
    if (k % 100 == 80) EXPECT_EQ(waitDone(e), musian::ExportJob::kDone);
  }
  stop = true;
  audio.join();
}

TEST(ScopeApi, BadArguments) {
  MusianLoudness l{};
  int64_t pos = 0;
  float x[128];
  EXPECT_EQ(musian_scope_watch(nullptr, 0, -1, 1), -1);
  EXPECT_EQ(musian_scope_read(nullptr, 0, -1, &pos, x, 1), -1);
  EXPECT_EQ(musian_scope_spectrum(nullptr, 0, -1, x, 64, 2048), -1);
  EXPECT_EQ(musian_loudness(nullptr, 0, -1, &l), -1);
  EXPECT_EQ(musian_loudness_reset(nullptr, 0, -1), -1);
  MusianEngine* e = musian_create(kRate);
  EXPECT_EQ(musian_scope_read(e, 0, -1, &pos, x, 1), -1);  // not watched
  EXPECT_EQ(musian_loudness(e, 0, -1, &l), -1);
  EXPECT_EQ(musian_scope_watch(e, 0, -1, 1), 0);
  EXPECT_EQ(musian_scope_read(e, 0, -1, nullptr, x, 1), -1);
  EXPECT_EQ(musian_scope_read(e, 0, -1, &pos, nullptr, 1), -1);
  EXPECT_EQ(musian_scope_read(e, 0, -1, &pos, x, -1), -1);
  EXPECT_EQ(musian_scope_spectrum(e, 0, -1, x, 1, 2048), -1);
  EXPECT_EQ(musian_scope_spectrum(e, 0, -1, x, 64, 1000), -1);
  EXPECT_EQ(musian_scope_spectrum(e, 0, -1, nullptr, 64, 2048), -1);
  EXPECT_EQ(musian_loudness(e, 0, -1, nullptr), -1);
  std::vector<float> out(9600 * 2);
  musian_render_offline(e, out.data(), 9600);
  EXPECT_EQ(musian_scope_read(e, 0, -1, &pos, x, 64), 64);
  EXPECT_EQ(pos, 64);
  EXPECT_EQ(musian_scope_spectrum(e, 0, -1, x, 64, 2048), 64);
  EXPECT_EQ(musian_loudness(e, 0, -1, &l), 1);
  EXPECT_EQ(l.integrated, -144.f);
  EXPECT_EQ(musian_loudness_reset(e, 0, -1), 0);
  EXPECT_EQ(musian_scope_watch(e, 0, -1, 0), 0);
  EXPECT_EQ(musian_scope_watch(e, 0, -1, 0), -1);
  musian_destroy(e);
}

// ---- Load ----------------------------------------------------------------

namespace {
// A clock that moves by gStep each time it is read.
int64_t gStep = 0, gReads = 0;
int64_t steppingNow() {
  ++gReads;
  return gNow += gStep;
}
constexpr int64_t kMs = 1'000'000, kUs = 1000;
constexpr int kBlock = 480;  // 10 ms

float loadOf(Engine& e, Engine::LoadItem::Kind kind, int id, int slot = -1) {
  for (const auto& it : e.cpuItems())
    if (it.kind == kind && it.id == id && it.slot == slot) return it.load;
  return 0.f;
}
}  // namespace

TEST(Load, AveragePeakAndLateBlocks) {
  gNow = gReads = 0;
  gStep = kMs;
  Engine e(kRate, nullptr);
  e.setClockForTest(steppingNow);
  EXPECT_EQ(e.cpuLoad().average, 0.f);  // nothing rendered yet
  gReads = 0;
  render(e, 50 * kBlock);
  EXPECT_EQ(gReads, 100);  // two reads per block, nothing else is timed
  EXPECT_NEAR(e.cpuLoad().average, 0.1, 1e-6);
  EXPECT_NEAR(e.cpuLoad().peak, 0.1, 1e-6);
  EXPECT_EQ(e.cpuLoad().late, 0);
  gStep = 12 * kMs;
  render(e, kBlock);
  gStep = kMs;
  render(e, 49 * kBlock);
  EXPECT_NEAR(e.cpuLoad().average, (49 * 0.1 + 1.2) / 50, 1e-5);
  EXPECT_NEAR(e.cpuLoad().peak, 1.2, 1e-5);
  EXPECT_EQ(e.cpuLoad().late, 1);
  render(e, 50 * kBlock);
  EXPECT_NEAR(e.cpuLoad().peak, 1.2, 1e-5);  // held one window more
  render(e, 50 * kBlock);
  EXPECT_NEAR(e.cpuLoad().peak, 0.1, 1e-6);
  EXPECT_EQ(e.cpuLoad().late, 1);
  gNow += 300 * kMs;  // the device stopped
  EXPECT_EQ(e.cpuLoad().average, 0.f);
  EXPECT_EQ(e.cpuLoad().peak, 0.f);
  EXPECT_EQ(e.cpuLoad().late, 1);
  gStep = 0;
}

// Low latency and exclusive mode: small blocks, not all of one size.
TEST(Load, SmallAndMixedBlocks) {
  gNow = 0;
  gStep = kMs;
  Engine e(kRate, nullptr);
  e.setClockForTest(steppingNow);
  render(e, kRate, 128);  // 1 ms of each 2.67 ms
  EXPECT_NEAR(e.cpuLoad().average, 0.375, 1e-3);
  EXPECT_NEAR(e.cpuLoad().peak, 0.375, 1e-3);
  EXPECT_EQ(e.cpuLoad().late, 0);
  for (int k = 0; k < 400; ++k) {
    render(e, 96, 96);    // 2 ms: half
    render(e, 480, 480);  // 10 ms: a tenth
  }
  EXPECT_NEAR(e.cpuLoad().average, 2.0 / 12, 1e-2);  // by time, not by block
  EXPECT_NEAR(e.cpuLoad().peak, 0.5, 1e-3);
  EXPECT_EQ(e.cpuLoad().late, 0);
  render(e, 32, 32);  // 0.67 ms
  EXPECT_EQ(e.cpuLoad().late, 1);
  gStep = 0;
}

TEST(Load, DetailPerChannelInsertAndEffect) {
  gNow = 0;
  gStep = 10 * kUs;  // each timed piece takes 0.001 of a block
  Engine e(kRate, nullptr);
  e.setClockForTest(steppingNow);
  const fs::path p = processTempDir() / "long.wav";
  {
    std::vector<float> x(static_cast<size_t>(kRate) * 30, 0.1f);
    musian::WavWriter w;
    ASSERT_TRUE(w.open(p, kRate, 1, musian::WavWriter::kFloat32));
    ASSERT_TRUE(w.write(x.data(), x.data(), static_cast<int>(x.size())));
    ASSERT_TRUE(w.finish());
  }
  const int sample = e.addChannel(u8(p));
  const int synth = e.addSynthChannel();
  ASSERT_GT(sample, 0);
  e.routeChannel(sample, 4);
  e.routeChannel(synth, 0);
  e.fxSet(4, 0, kUtility);
  e.fxSet(4, 3, kFilter);
  e.previewChannel(sample);
  using Item = Engine::LoadItem;
  render(e, 100 * kBlock);
  EXPECT_TRUE(e.cpuItems().empty());  // off by default
  e.setCpuDetail(true);
  render(e, 49 * kBlock);
  EXPECT_TRUE(e.cpuItems().empty());  // the first window is not over
  render(e, kBlock);
  EXPECT_NEAR(loadOf(e, Item::kChannel, sample), 0.001, 1e-6);
  EXPECT_NEAR(loadOf(e, Item::kChannel, synth), 0.001, 1e-6);
  EXPECT_NEAR(loadOf(e, Item::kEffect, 4, 0), 0.001, 1e-6);
  EXPECT_NEAR(loadOf(e, Item::kEffect, 4, 3), 0.001, 1e-6);
  EXPECT_NEAR(loadOf(e, Item::kInsert, 4), 0.005, 1e-6);  // with its effects
  EXPECT_NEAR(loadOf(e, Item::kInsert, 0), 0.001, 1e-6);
  EXPECT_EQ(e.cpuItems().size(), 6u);  // idle inserts are not there
  EXPECT_EQ(e.cpuItems()[0].kind, Item::kInsert);
  EXPECT_EQ(e.cpuItems()[0].id, 4);

  // The load goes with an effect that moves, and ends with what is removed.
  e.fxMove(4, 3, 7);
  EXPECT_NEAR(loadOf(e, Item::kEffect, 4, 7), 0.001, 1e-6);
  EXPECT_EQ(loadOf(e, Item::kEffect, 4, 3), 0.f);
  render(e, 50 * kBlock);
  EXPECT_NEAR(loadOf(e, Item::kEffect, 4, 7), 0.001, 1e-6);
  e.fxSet(4, 7, 0);
  EXPECT_EQ(loadOf(e, Item::kEffect, 4, 7), 0.f);
  e.removeChannel(synth);
  EXPECT_EQ(loadOf(e, Item::kChannel, synth), 0.f);
  e.fxEnable(4, 0, false);
  render(e, 100 * kBlock);
  EXPECT_EQ(loadOf(e, Item::kEffect, 4, 0), 0.f);
  EXPECT_NEAR(loadOf(e, Item::kInsert, 4), 0.001, 1e-6);

  // An export is not measured; the loads come back after it.
  const fs::path out = processTempDir() / "load.wav";
  e.exportStart(u8(out), 2, 2, 1, 1, false);
  ASSERT_EQ(waitDone(e), musian::ExportJob::kDone);
  e.previewChannel(sample);
  render(e, 100 * kBlock);
  EXPECT_NEAR(loadOf(e, Item::kInsert, 4), 0.001, 1e-6);
  EXPECT_NEAR(loadOf(e, Item::kChannel, sample), 0.001, 1e-6);

  gNow += 300 * kMs;
  EXPECT_TRUE(e.cpuItems().empty());  // at rest
  render(e, kBlock);
  EXPECT_FALSE(e.cpuItems().empty());
  e.setCpuDetail(false);
  EXPECT_TRUE(e.cpuItems().empty());
  render(e, 100 * kBlock);
  e.setCpuDetail(true);
  render(e, kBlock);
  EXPECT_TRUE(e.cpuItems().empty());  // nothing old comes back
  gStep = 0;
}

TEST(Load, Api) {
  MusianCpuLoad c{};
  MusianLoadItem items[4];
  EXPECT_EQ(musian_cpu_load(nullptr, &c), -1);
  EXPECT_EQ(musian_cpu_detail(nullptr, 1), -1);
  EXPECT_EQ(musian_cpu_items(nullptr, items, 4), -1);
  MusianEngine* e = musian_create(kRate);
  EXPECT_EQ(musian_cpu_load(e, nullptr), -1);
  EXPECT_EQ(musian_cpu_items(e, nullptr, 4), -1);
  EXPECT_EQ(musian_cpu_items(e, items, -1), -1);
  EXPECT_EQ(musian_cpu_detail(e, 1), 0);
  std::vector<float> out(static_cast<size_t>(kRate) * 2);
  for (int k = 0; k < 100; ++k) musian_render_offline(e, out.data(), kBlock);
  EXPECT_EQ(musian_cpu_load(e, &c), 0);
  EXPECT_GT(c.average, 0.f);
  EXPECT_GE(c.peak, c.average);
  ASSERT_EQ(musian_cpu_items(e, items, 4), 1);  // Master
  EXPECT_EQ(items[0].kind, 1);
  EXPECT_EQ(items[0].id, 0);
  EXPECT_EQ(items[0].slot, -1);
  EXPECT_EQ(musian_cpu_items(e, items, 0), 0);
  musian_destroy(e);
}
