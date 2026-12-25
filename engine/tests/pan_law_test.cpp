// The project's pan law: circular (as always) or triangular.
#include <gtest/gtest.h>

#include <cmath>
#include <string>
#include <vector>

#include "engine.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "test_dir.h"

using musian::Engine;
using musian::Instrument;

namespace {
constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

std::string tone() {
  static const std::string path = [] {
    std::vector<float> s;
    for (int i = 0; i < 48000; ++i) s.push_back(0.4f * static_cast<float>(std::sin(i * 2 * kPi * 440 / kRate)));
    const auto p = (processTempDir() / "pan_tone.wav").string();
    musian::WavWriter w;
    EXPECT_TRUE(w.open(p, kRate, 2, musian::WavWriter::kFloat32) && w.write(s.data(), s.data(), 48000) && w.finish());
    return p;
  }();
  return path;
}

// What sounds: 0 clip, 1 sampler, 2 synth, 3.. the instruments.
enum Source { kClip, kSampler, kSynth, kKick, kTriOsc, kSources };

struct Out {
  std::vector<float> l, r;
};
Out render(Source src, int law, float pan, bool notePan = false) {
  Engine e(kRate, nullptr);
  if (law >= 0) EXPECT_EQ(e.setPanLaw(law), 0);
  int ch = 0;
  if (src == kClip) {
    const int t = e.addTrack();
    EXPECT_GT(e.loadClip(t, tone(), 0), 0);
    e.setTrackPan(t, pan);
    e.setSongMode(true);
  } else {
    ch = src == kSampler ? e.addChannel(tone())
         : src == kSynth ? e.addSynthChannel()
                         : e.addInstrumentChannel(src == kKick ? Instrument::kKick : Instrument::kTriOsc);
    EXPECT_GT(ch, 0);
    if (notePan) {
      musian::Note n;
      n.start = 0;
      n.length = 96;
      n.pitch = 60;
      n.velocity = 0.8f;
      n.pan = pan;
      EXPECT_EQ(e.setChannelNoteList(-1, ch, {n}), 0);
    } else {
      EXPECT_EQ(e.setChannelPan(ch, pan), 0);
      EXPECT_EQ(e.setStep(ch, 0, true), 0);
    }
  }
  e.play();
  Out o;
  std::vector<float> b(480 * 2);
  for (int i = 0; i < 20; ++i) {
    e.renderOffline(b.data(), 480);
    for (int f = 0; f < 480; ++f) {
      o.l.push_back(b[static_cast<size_t>(f) * 2]);
      o.r.push_back(b[static_cast<size_t>(f) * 2 + 1]);
    }
  }
  return o;
}
double rms(const std::vector<float>& v) {
  double s = 0;
  for (float x : v) s += static_cast<double>(x) * static_cast<double>(x);
  return std::sqrt(s / static_cast<double>(v.size()));
}
}  // namespace

TEST(PanLaw, CircularIsTheDefaultBitForBit) {
  for (int s = 0; s < kSources; ++s)
    for (float pan : {-1.f, -0.3f, 0.f, 0.7f}) {
      const Out a = render(static_cast<Source>(s), -1, pan), b = render(static_cast<Source>(s), 0, pan);
      EXPECT_GT(rms(a.l) + rms(a.r), 0.001) << s;
      EXPECT_EQ(a.l, b.l) << s;
      EXPECT_EQ(a.r, b.r) << s;
    }
}

TEST(PanLaw, TriangularGainsPerSource) {
  for (int s = 0; s < kSources; ++s) {
    const Out c = render(static_cast<Source>(s), 1, 0.f), c0 = render(static_cast<Source>(s), 0, 0.f);
    const double l0 = rms(c.l), r0 = rms(c.r);
    ASSERT_GT(l0, 0.001) << s;
    EXPECT_NEAR(l0, rms(c0.l), l0 * 1e-4) << s;  // a centred sound keeps its level
    for (float pan : {-1.f, -0.5f, 0.25f, 1.f}) {
      const Out o = render(static_cast<Source>(s), 1, pan);
      EXPECT_NEAR(rms(o.l) / l0, 1.0 - static_cast<double>(pan), 1e-3) << s << " " << pan;
      EXPECT_NEAR(rms(o.r) / r0, 1.0 + static_cast<double>(pan), 1e-3) << s << " " << pan;
    }
  }
}

TEST(PanLaw, NotePanFollowsTheLaw) {
  for (int s = kSampler; s < kSources; ++s) {
    const Out c = render(static_cast<Source>(s), 1, 0.f, true);
    const Out o = render(static_cast<Source>(s), 1, 0.5f, true);
    EXPECT_NEAR(rms(o.l) / rms(c.l), 0.5, 2e-3) << s;
    EXPECT_NEAR(rms(o.r) / rms(c.r), 1.5, 2e-3) << s;
    const Out k = render(static_cast<Source>(s), 0, 0.5f, true);
    EXPECT_NEAR(rms(k.l) / rms(c.l), std::sqrt(2.0) * std::cos(0.375 * kPi), 2e-3) << s;
  }
}

TEST(PanLaw, CApi) {
  EXPECT_EQ(musian_set_pan_law(nullptr, 0), -1);
  MusianEngine* e = musian_create(kRate);
  EXPECT_EQ(musian_set_pan_law(e, 0), 0);
  EXPECT_EQ(musian_set_pan_law(e, 1), 0);
  EXPECT_EQ(musian_set_pan_law(e, 2), -1);
  EXPECT_EQ(musian_set_pan_law(e, -1), -1);
  musian_destroy(e);
}
