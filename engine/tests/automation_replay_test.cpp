// A song played again, from any place, sounds as it did the first time and as
// its export: automation of what played before does not stay.
#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <thread>
#include <vector>

#include "core/auto_value.h"
#include "core/automation.h"
#include "engine.h"
#include "instruments/instrument.h"
#include "io/wav_writer.h"
#include "synth/synth_params.h"
#include "test_dir.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::AutoTarget;
using musian::Engine;

namespace {
constexpr int kRate = 48000;
constexpr int64_t kBar = 96000;  // 120 BPM: a tick is 250 frames, a step 6000
constexpr int64_t kSong = 2 * kBar;
constexpr int64_t kFadeFrom = 24000, kFadeTo = 72000, kSecondFrom = 120000, kSecondTo = 132000;

enum Source { kSampler, kTriOsc, kSynth };
struct Kind {
  int kind;
  Source source;
};
const Kind kKinds[] = {
    {musian::kAutoChannelVolume, kSampler},    {musian::kAutoChannelVolume, kTriOsc},
    {musian::kAutoChannelPan, kSampler},       {musian::kAutoChannelPan, kTriOsc},
    {musian::kAutoChannelPitch, kSampler},     {musian::kAutoChannelPitch, kTriOsc},
    {musian::kAutoInsertVolume, kSampler},     {musian::kAutoInsertPan, kSampler},
    {musian::kAutoFxParam, kSampler},          {musian::kAutoSynthParam, kSynth},
    {musian::kAutoMasterVolume, kSampler},     {musian::kAutoChannelModX, kTriOsc},
    {musian::kAutoChannelModY, kTriOsc},       {musian::kAutoChannelLevelPan, kSampler},
    {musian::kAutoChannelLevelVol, kTriOsc},   {musian::kAutoChannelLevelModX, kTriOsc},
    {musian::kAutoChannelLevelModY, kTriOsc},  {musian::kAutoTempo, kSampler},
    {musian::kAutoSendLevel, kSampler},        {musian::kAutoInstrumentParam, kTriOsc},
};

fs::path dir() {
  const fs::path d =
      processTempDir() / "replay" / ::testing::UnitTest::GetInstance()->current_test_info()->name();
  fs::create_directories(d);
  return d;
}
std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}

// Two bars of short notes on every step; the target of the kind fades out in
// the first bar and has a second clip in the second one.
struct Song {
  Engine e{kRate, nullptr};
  int ch = 0, track = 0, id = 0;
  AutoTarget target;

  explicit Song(const Kind& k, bool clips = true) {
    if (k.source == kSampler) {
      const fs::path p = dir() / "sine.wav";
      if (!fs::exists(p)) {
        std::vector<float> x(3000);
        for (size_t i = 0; i < x.size(); ++i) x[i] = 0.4f * std::sin(0.05f * static_cast<float>(i));
        musian::WavWriter w;
        EXPECT_TRUE(w.open(p, kRate, 1, musian::WavWriter::kFloat32));
        EXPECT_TRUE(w.write(x.data(), x.data(), static_cast<int>(x.size())));
        EXPECT_TRUE(w.finish());
      }
      ch = e.addChannel(u8(p));
      for (int s = 0; s < 16; ++s) EXPECT_EQ(e.setStep(ch, s, true), 0);
    } else {
      ch = e.addInstrumentChannel(k.source == kSynth ? musian::Instrument::kSynth : musian::Instrument::kTriOsc);
      std::vector<int32_t> st(16), len(16, 12);
      std::vector<uint8_t> pitch(16, 57);
      std::vector<float> vel(16, 0.8f);
      for (int s = 0; s < 16; ++s) st[static_cast<size_t>(s)] = 24 * s;
      e.setChannelNotesIn(1, ch, st.data(), len.data(), pitch.data(), vel.data(), nullptr, 16);
    }
    EXPECT_GT(ch, 0);
    EXPECT_EQ(e.routeChannel(ch, 1), 0);
    EXPECT_EQ(e.setChannelVolume(ch, 0.7f), 0);
    EXPECT_EQ(e.setChannelPan(ch, 0.2f), 0);
    EXPECT_EQ(e.setInsertVolume(1, 0.9f), 0);
    e.setMasterVolume(0.8f);
    target = {k.kind, 0, 0, 0};
    switch (k.kind) {
      case musian::kAutoInsertVolume:
      case musian::kAutoInsertPan: target.a = 1; break;
      case musian::kAutoFxParam:
        EXPECT_EQ(e.fxSet(1, 0, 1), 0);
        EXPECT_EQ(e.fxParam(1, 0, 1, 0.9f), 0);
        target = {k.kind, 1, 0, 1};
        break;
      case musian::kAutoSynthParam: target = {k.kind, ch, musian::synth::kOsc1Level, 0}; break;
      case musian::kAutoInstrumentParam: target.a = ch; break;
      case musian::kAutoSendLevel:
        EXPECT_EQ(e.mixerSend(1, 40, 0.6f, false), 0);
        target = {k.kind, 1, 40, 0};
        break;
      case musian::kAutoMasterVolume:
      case musian::kAutoTempo: break;
      default: target.a = ch;
    }
    if (k.source == kTriOsc) {  // the filter that Mod X / Mod Y move
      EXPECT_EQ(e.setInsParam(ch, 5, 0, 0.4f), 0);
      EXPECT_EQ(e.setInsParam(ch, 5, 1, 0.3f), 0);
    }
    EXPECT_GT(e.addPatternClip(e.addTrack(), 1, 0, kSong, 0), 0);
    track = e.addTrack();
    EXPECT_EQ(e.setSongMode(true), 0);
    if (!clips) return;
    id = curve({0, 192}, {0.85f, 0.1f});
    add(id, kFadeFrom, kFadeTo - kFadeFrom);
    add(curve({0, 48}, {0.3f, 0.6f}), kSecondFrom, kSecondTo - kSecondFrom);
  }
  int curve(std::vector<float> ticks, std::vector<float> values) {
    const int a = e.automationCreate(target);
    EXPECT_GT(a, 0);
    EXPECT_EQ(e.automationSetPoints(a, ticks.data(), values.data(), nullptr, nullptr, static_cast<int>(ticks.size())), 0);
    return a;
  }
  void add(int a, int64_t start, int64_t length) { EXPECT_GT(e.addAutomationClip(track, a, start, length, 0), 0); }
  std::vector<float> render(int64_t frames, int block = 480) {
    std::vector<float> out(static_cast<size_t>(frames) * 2);
    for (int64_t f = 0; f < frames; f += block)
      e.renderOffline(out.data() + 2 * f, static_cast<int>(std::min<int64_t>(block, frames - f)));
    return out;
  }
  std::vector<float> playFrom(int64_t frame, int block = 480) {
    EXPECT_EQ(e.seek(frame), 0);
    e.play();
    return render(kSong - frame, block);
  }
  void playThrough(int block = 480) {
    e.play();
    render(kSong, block);
    rest(block);
  }
  void rest(int block = 480) {  // stopped, until all has rung out
    e.stop();
    render(kBar, block);
  }
  std::vector<float> exported() {
    const fs::path p = dir() / "song.wav";
    EXPECT_EQ(e.exportStart(u8(p), 2, 2, 0, 1, false), 0);
    while (e.exportState() == musian::ExportJob::kRunning) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    const auto w = wavtest::read(p);
    EXPECT_TRUE(w.ok);
    return w.floats;
  }
};

// The largest difference between `out`, played from song frame `at`, and the
// export, in song frames [from, to).
double off(const std::vector<float>& out, int64_t at, const std::vector<float>& exp, int64_t from, int64_t to) {
  if (exp.size() < static_cast<size_t>(2 * to) || out.size() < static_cast<size_t>(2 * (to - at))) return 1e9;
  double worst = 0;
  for (int64_t i = 2 * from; i < 2 * to; ++i)
    worst = std::max(worst, std::fabs(static_cast<double>(out[static_cast<size_t>(i - 2 * at)]) - exp[static_cast<size_t>(i)]));
  return worst;
}
constexpr double kSame = 2e-4;
constexpr int64_t kSettle = 12000;  // the voices and smoothers of the start
}  // namespace

TEST(AutomationReplay, EveryKindFromAnyPlaceEqualsTheExport) {
  for (const Kind& k : kKinds) {
    SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source);
    std::vector<float> exp;
    {
      Song s(k), plain(k, false);
      exp = s.exported();
      const double heard = off(plain.exported(), 0, exp, kFadeTo, kSong);
      if (k.kind != musian::kAutoTempo) ASSERT_GT(heard, 1e-3);  // the test would see it
    }
    for (const auto& [from, again] : std::vector<std::pair<int64_t, bool>>{
             {0, true}, {48000, true}, {84000, false}, {84000, true}, {144000, false}}) {
      Song s(k);
      if (again) s.playThrough();
      const auto out = s.playFrom(from);
      EXPECT_LT(off(out, from, exp, from + kSettle, kSong), kSame) << "from " << from << (again ? ", again" : "");
    }
  }
}

TEST(AutomationReplay, ALoopEqualsTheExportInEveryPass) {
  constexpr int64_t kA = 12000, kB = 108000;
  for (const Kind& k : kKinds) {
    SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source);
    Song s(k);
    const auto exp = s.exported();
    ASSERT_EQ(s.e.setLoop(kA, kB, true), 0);
    s.e.seek(kA);
    s.e.play();
    for (int pass = 0; pass < 3; ++pass) {
      const auto out = s.render(kB - kA);
      EXPECT_LT(off(out, kA, exp, kA + (pass > 0 ? 6000 : kSettle), kB), kSame) << "pass " << pass;
    }
  }
}

TEST(AutomationReplay, PatternsPlayWithTheKnobsAfterTheSong) {
  for (const Kind& k : kKinds) {
    SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source);
    Song fresh(k), s(k);
    const auto song = s.exported();
    fresh.e.setSongMode(false);
    fresh.e.play();
    const auto want = fresh.render(kBar);
    s.playThrough();
    s.e.setSongMode(false);
    s.e.seek(0);
    s.e.play();
    const auto got = s.render(kBar);
    EXPECT_EQ(s.e.automationValue(s.target), -1.f);
    double worst = 0;
    for (size_t i = 2 * kSettle; i < got.size(); ++i) worst = std::max(worst, std::fabs(double(got[i]) - want[i]));
    EXPECT_LT(worst, kSame);
    s.rest();
    s.e.setSongMode(true);  // and the song again, after its fade
    EXPECT_LT(off(s.playFrom(84000), 84000, song, 84000 + kSettle, kSong), kSame);
  }
}

// What the screen reads follows: the value in force at the playhead, or none.
TEST(AutomationReplay, TheValueReadBackIsThatOfThePlace) {
  Song s({musian::kAutoInsertVolume, kSampler});
  s.playThrough();
  EXPECT_NEAR(s.e.automationValue(s.target), 0.6f, 1e-6f);  // what rings out keeps it
  s.e.seek(0);
  s.render(480);
  EXPECT_EQ(s.e.automationValue(s.target), -1.f);
  s.e.seek(100000);
  s.render(480);
  EXPECT_NEAR(s.e.automationValue(s.target), 0.1f, 1e-6f);
  s.e.seek(48000);
  s.render(480);
  EXPECT_NEAR(s.e.automationValue(s.target), 0.475f, 1e-3f);
}

// Going on from the same place, and edits while playing, change nothing: a
// knob moved by hand after the fade stays.
TEST(AutomationReplay, StopAndPlayOrAnEditKeepWhatIsHeard) {
  Song s({musian::kAutoInsertVolume, kSampler});
  s.e.play();
  s.render(84000);
  ASSERT_EQ(s.e.setInsertVolume(1, 0.5f), 0);
  const auto level = [&] {
    const auto o = s.render(6000);
    return *std::max_element(o.begin(), o.end());
  };
  s.render(6000);
  const float byHand = level();
  s.e.pause();
  s.render(480);
  EXPECT_EQ(s.e.position(), 96000);
  s.render(6000 * 2);
  s.e.play();
  EXPECT_NEAR(level(), byHand, 1e-4f);
  s.add(s.id, 160000, 1000);  // another snapshot
  EXPECT_NEAR(level(), byHand, 1e-4f);
}

// After a fade-out the echoes of the last notes stay as low when it stops; the
// next key is heard at the knob's level.
TEST(AutomationReplay, WhatRingsOutAfterStopDoesNotGetLouder) {
  for (const auto& [rewound, fromStart] : std::vector<std::pair<bool, bool>>{{false, false}, {true, false}, {false, true}}) {
    SCOPED_TRACE(fromStart);
    Song s({musian::kAutoMasterVolume, kSampler}, !fromStart);
    if (fromStart) s.add(s.curve({0, 336, 337, 400}, {0.85f, 0.05f, 0.05f, 0.05f}), 0, 100000);  // a clip covers the start
    ASSERT_EQ(s.e.setInsertDelay(1, 400.f), 0);
    s.e.play();
    s.render(84000);
    const auto peak = [](const std::vector<float>& o) { return *std::max_element(o.begin(), o.end()); };
    const float low = peak(s.render(6000));
    s.e.stop();
    if (rewound) s.e.seek(0);
    const float rest = peak(s.render(24000));
    EXPECT_GT(rest, low * 0.5f);
    EXPECT_LE(rest, low * 1.01f);
    s.render(48000);
    ASSERT_EQ(s.e.previewChannel(s.ch), 0);
    EXPECT_GT(peak(s.render(30000)), low * 4.f);
    EXPECT_NEAR(s.e.automationValue(s.target), fromStart ? 0.85f : -1.f, 1e-6f);
  }
}

// The first key after a fade to silence sounds as in a new engine, from its
// first frame.
TEST(AutomationReplay, TheFirstKeyAfterStopKeepsItsAttack) {
  for (const Kind& k : {Kind{musian::kAutoInsertVolume, kSampler}, Kind{musian::kAutoMasterVolume, kSampler},
                        Kind{musian::kAutoChannelVolume, kSampler}, Kind{musian::kAutoSendLevel, kSampler},
                        Kind{musian::kAutoChannelVolume, kTriOsc}, Kind{musian::kAutoChannelLevelVol, kTriOsc}})
    for (const int block : {480, 1056}) {
      SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source << " block " << block);
      const auto key = [&](bool played) {
        Song s(k, false);
        if (k.kind == musian::kAutoSendLevel) EXPECT_EQ(s.e.mixerToMaster(1, false), 0);
        s.add(s.curve({0, 192}, {0.85f, 0.f}), kFadeFrom, kFadeTo - kFadeFrom);
        if (played) {
          s.e.play();
          s.render(84480, block);
          s.rest(block);
        } else {
          s.render(480, block);
        }
        EXPECT_EQ(s.e.liveNoteOn(s.ch, 60, 0.8f), 0);
        return s.render(2112, block);
      };
      const auto want = key(false), got = key(true);
      double heard = 0, worst = 0;
      for (size_t i = 0; i < want.size(); ++i) {
        heard = std::max(heard, std::fabs(static_cast<double>(want[i])));
        worst = std::max(worst, std::fabs(static_cast<double>(got[i]) - want[i]));
      }
      EXPECT_GT(heard, 0.01);
      EXPECT_LT(worst, kSame);
    }
}

// The playhead stands after a fade, the automation is edited, then Play.
TEST(AutomationReplay, AnEditWhileStoppedIsHeardOnPlay) {
  enum { kDelete, kAdd, kRaise, kMute };
  for (const Kind& k : {Kind{musian::kAutoInsertVolume, kSampler}, Kind{musian::kAutoChannelVolume, kSampler},
                        Kind{musian::kAutoMasterVolume, kSampler}, Kind{musian::kAutoInstrumentParam, kTriOsc}})
    for (const int edit : {kDelete, kAdd, kRaise, kMute})
      for (const bool paused : {false, true})
        for (const int rendered : {480, 0}) {  // a block between the edit and Play, or both in one
          SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " edit " << edit << " paused " << paused
                                            << " rendered " << rendered);
          Song s(k, false);
          int clip = 0;
          if (edit != kAdd) {
            s.id = s.curve({0, 192}, {0.85f, 0.1f});
            clip = s.e.addAutomationClip(s.track, s.id, kFadeFrom, kFadeTo - kFadeFrom, 0);
            ASSERT_GT(clip, 0);
          }
          if (paused) {
            s.e.play();
            s.render(84000);
            s.e.pause();
          } else {
            s.e.seek(84000);
          }
          s.render(48000);
          if (edit == kDelete) ASSERT_EQ(s.e.automationDelete(s.id), 0);
          if (edit == kAdd) s.add(s.curve({0, 192}, {0.85f, 0.1f}), kFadeFrom, kFadeTo - kFadeFrom);
          const float t[2] = {0, 192}, v[2] = {0.85f, 0.95f};
          if (edit == kRaise) ASSERT_EQ(s.e.automationSetPoints(s.id, t, v, nullptr, nullptr, 2), 0);
          if (edit == kMute) ASSERT_EQ(s.e.setClipMute(clip, true), 0);
          if (rendered) s.render(rendered);
          s.e.play();
          const auto out = s.render(kSong - 84000);
          if (k.source == kSampler) {
            EXPECT_LT(off(out, 84000, s.exported(), 84000 + kSettle, kSong), kSame);
            continue;
          }
          // Tri Osc draws its phases by the notes since Play: against a new
          // engine that has the edit from the beginning.
          Song want(k, false);
          if (edit == kAdd || edit == kRaise)
            want.add(want.curve({0, 192}, {0.85f, edit == kAdd ? 0.1f : 0.95f}), kFadeFrom, kFadeTo - kFadeFrom);
          const auto ref = want.playFrom(84000);
          double worst = 0;
          for (size_t i = 2 * kSettle; i < ref.size(); ++i) worst = std::max(worst, std::fabs(double(out[i]) - ref[i]));
          EXPECT_LT(worst, kSame);
        }
}

// Another edit (a pattern clip) while paused is none of the automation: the
// knob moved by hand stays.
TEST(AutomationReplay, AnotherEditWhilePausedChangesNothing) {
  Song s({musian::kAutoInsertVolume, kSampler});
  s.e.play();
  s.render(84000);
  ASSERT_EQ(s.e.setInsertVolume(1, 0.5f), 0);
  const auto level = [&] {
    const auto o = s.render(6000);
    return *std::max_element(o.begin(), o.end());
  };
  s.render(6000);
  const float byHand = level();
  s.e.pause();
  s.render(4800);
  ASSERT_GT(s.e.addPatternClip(s.track, 1, 400000, 96000, 0), 0);
  s.render(480);
  s.e.play();
  EXPECT_NEAR(level(), byHand, 1e-4f);
}

TEST(AutomationReplay, NoClickWhereThePlaceChanges) {
  enum { kLoop, kSeek, kPat };
  for (const Kind& k : kKinds) {
    if (k.kind == musian::kAutoTempo || k.source == kSynth || k.kind == musian::kAutoInstrumentParam) continue;
    for (const int how : {kLoop, kSeek, kPat}) {
      SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source << " how " << how);
      Song s(k, false);
      // One low tone held through it all: a jump of the gain is a jump of it.
      if (k.source == kSampler) {
        const fs::path p = dir() / "low.wav";
        if (!fs::exists(p)) {
          std::vector<float> x(400000);
          for (size_t i = 0; i < x.size(); ++i) x[i] = 0.4f * std::cos(0.0005f * static_cast<float>(i));
          musian::WavWriter w;
          ASSERT_TRUE(w.open(p, kRate, 1, musian::WavWriter::kFloat32));
          ASSERT_TRUE(w.write(x.data(), x.data(), static_cast<int>(x.size())));
          ASSERT_TRUE(w.finish());
        }
        for (int i = 0; i < 16; ++i) s.e.setStep(s.ch, i, false);
        s.ch = s.e.addChannel(u8(p));
        ASSERT_GT(s.ch, 0);
        ASSERT_EQ(s.e.routeChannel(s.ch, 1), 0);
        ASSERT_EQ(s.e.setChannelVolume(s.ch, 0.7f), 0);
        if (s.target.kind <= musian::kAutoChannelPitch || s.target.kind == musian::kAutoChannelLevelPan) s.target.a = s.ch;
      }
      const int32_t st = 0, len = 384;
      const uint8_t pitch = k.source == kSampler ? 72 : 36;
      const float vel = 0.8f;
      s.e.setChannelNotesIn(1, s.ch, &st, &len, &pitch, &vel, nullptr, 1);
      s.add(s.curve({0, 192}, {0.85f, 0.1f}), kFadeFrom, kFadeTo - kFadeFrom);
      if (how == kLoop) ASSERT_EQ(s.e.setLoop(6000, 84000, true), 0);
      s.e.play();
      auto out = s.render(84000);
      if (how == kSeek) s.e.seek(6000);
      if (how == kPat) s.e.setSongMode(false);
      const auto more = s.render(6000);
      out.insert(out.end(), more.begin(), more.end());
      const auto step = [&](size_t f) {
        return std::max(std::fabs(out[2 * f] - out[2 * f - 2]), std::fabs(out[2 * f + 1] - out[2 * f - 1]));
      };
      float usual = 0.f;
      for (size_t f = 10000; f < 24000; ++f) usual = std::max(usual, step(f));  // at the knob's level
      float worst = 0.f;
      for (size_t f = 83990; f < 84600; ++f) worst = std::max(worst, step(f));
      EXPECT_LT(worst, 1.5f * usual + 0.004f);
    }
  }
}

TEST(AutomationReplay, OneResultForEveryBlockSize) {
  for (const Kind& k : kKinds) {
    SCOPED_TRACE(::testing::Message() << "kind " << k.kind << " source " << k.source);
    std::vector<float> first;
    for (const int block : {64, 480, 1056}) {
      Song s(k);
      std::vector<float> all;
      const auto take = [&](int64_t frames) {
        const auto o = s.render(frames, block);
        all.insert(all.end(), o.begin(), o.end());
      };
      EXPECT_EQ(s.e.setLoop(12000, 108000, true), 0);
      s.e.play();
      take(126720);  // whole blocks of all three; past the wrap
      s.e.stop();
      take(10560);
      s.e.seek(84000);
      s.e.play();
      take(31680);
      s.e.setSongMode(false);
      take(10560);
      s.e.setSongMode(true);
      take(10560);
      if (first.empty()) first = all;
      ASSERT_EQ(all.size(), first.size());
      for (size_t i = 0; i < all.size(); ++i) ASSERT_EQ(all[i], first[i]) << block << " frame " << i / 2;
    }
  }
}

TEST(AutomationReplay, TheCountInLeadsIntoTheSongAsItIs) {
  Song s({musian::kAutoInsertVolume, kSampler});
  const auto exp = s.exported();
  s.playThrough();
  ASSERT_EQ(s.e.setRecordFolder(u8(dir())), 0);
  ASSERT_EQ(s.e.recordSetNotes(true), 0);
  ASSERT_EQ(s.e.recordSet(true, true), 0);
  s.e.seek(0);
  s.e.play();
  s.render(kBar);  // one bar of clicks
  EXPECT_LT(off(s.render(kSong), 0, exp, 0, kSong), kSame);
  s.e.stop();
  s.render(480);
}

// An export between two plays changes nothing, and is not changed.
TEST(AutomationReplay, AnExportInBetween) {
  Song s({musian::kAutoInsertVolume, kSampler});
  const auto exp = s.exported();
  s.playThrough();
  s.e.seek(0);  // not rendered yet: the export takes the command
  EXPECT_EQ(s.exported(), exp);
  s.e.play();
  EXPECT_LT(off(s.render(kSong), 0, exp, kSettle, kSong), kSame);
}

TEST(AutomationReplay, AKnobMovedWhileItIsLetGoWins) {
  musian::AutoValue v(0.5f);
  std::atomic<bool> go{true};
  std::thread audio([&] {
    while (go.load()) {
      v.automate(0.1f);
      v.release();
    }
    v.release();
  });
  for (int i = 1; i <= 200000; ++i) v.set(static_cast<float>(i));
  go = false;
  audio.join();
  EXPECT_EQ(v.get(), 200000.f);
  v.automate(0.1f);
  v.set(3.f);
  v.release();
  EXPECT_EQ(v.get(), 3.f);
}

// Finding what played before a place takes one pass over the clips, and is
// done there only: while the song just plays it costs nothing.
TEST(AutomationReplay, AJumpAfterManyClipsIsCheap) {
  Engine e(kRate, nullptr);
  const int track = e.addTrack();
  std::vector<int> ids;
  for (int i = 1; i <= 64; ++i)
    for (const int kind : {musian::kAutoInsertVolume, musian::kAutoInsertPan}) {
      const int a = e.automationCreate({kind, i, 0, 0});
      const float t[2] = {0, 1}, v[2] = {0.2f, 0.7f};
      ASSERT_EQ(e.automationSetPoints(a, t, v, nullptr, nullptr, 2), 0);
      ids.push_back(a);
    }
  constexpr int kClips = 3000;
  for (int i = 0; i < kClips; ++i)
    ASSERT_GT(e.addAutomationClip(track, ids[static_cast<size_t>(i) % ids.size()], i * 256, 256, 0), 0);
  e.setSongMode(true);
  std::vector<float> out(64 * 2);
  const auto time = [&](bool jump) {
    double best = 1e9;
    for (int i = 0; i < 300; ++i) {
      if (jump) e.seek(kClips * 256 + (i % 2) * 6400);
      const auto t0 = std::chrono::steady_clock::now();
      e.renderOffline(out.data(), 64);
      best = std::min(best, std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - t0).count());
    }
    return best;
  };
  e.seek(kClips * 256);
  e.play();
  e.renderOffline(out.data(), 64);
  const double plain = time(false), jump = time(true);  // 300 jumps
  std::printf("[ bench ] 3000 clips, 128 targets: a block of 64 %.1f us, with a jump %.1f us\n", plain, jump);
  EXPECT_LT(jump - plain, 2000.0);  // loose (unoptimised Debug)
  EXPECT_NEAR(e.automationValue({musian::kAutoInsertVolume, 1, 0, 0}), 0.7f, 1e-6f);
}
