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

// Values stored from the build before the pan law existed (01c15b3): left and
// right level of each source at pans -1, -0.3, 0 and 0.7, by channel (clip:
// track) pan and by note pan.
TEST(PanLaw, TheDefaultStillSoundsAsBeforeTheLaw) {
  const float pans[] = {-1.f, -0.3f, 0.f, 0.7f};
  constexpr double kRef[][2] = {
    {0.4000000, 0.0000000}, {0.3410561, 0.2089994},
    {0.2828427, 0.2828427}, {0.0933782, 0.3889480},
    {0.3120000, 0.0000000}, {0.2660237, 0.1630195},
    {0.2206173, 0.2206173}, {0.0728350, 0.3033794},
    {0.2495483, 0.0000000}, {0.2127749, 0.1303886},
    {0.1764573, 0.1764573}, {0.0582559, 0.2426532},
    {0.1966100, 0.0000000}, {0.1676376, 0.1027284},
    {0.1390243, 0.1390243}, {0.0458977, 0.1911776},
    {0.2325140, 0.0000000}, {0.1982508, 0.1214882},
    {0.1644122, 0.1644122}, {0.0542793, 0.2260896},
    {0.3656402, 0.0000000}, {0.3117595, 0.1910465},
    {0.2585467, 0.2585467}, {0.0853570, 0.3555375},
    {0.3716910, 0.0000000}, {0.3169187, 0.1942080},
    {0.2628252, 0.2628252}, {0.0867695, 0.3614212},
    {0.1972032, 0.0000000}, {0.1681433, 0.1030384},
    {0.1394437, 0.1394437}, {0.0460362, 0.1917544},
    {0.2540352, 0.0000000}, {0.2166006, 0.1327330},
    {0.1796300, 0.1796300}, {0.0593033, 0.2470162},
  };
  int k = 0;
  for (int s = 0; s < kSources; ++s)
    for (int by = 0; by < 2; ++by)
      for (int p = 0; p < 4; ++p) {
        if (s == kClip && by) continue;
        const Out o = render(static_cast<Source>(s), -1, pans[p], by == 1);
        EXPECT_NEAR(rms(o.l), kRef[k][0], 2e-6) << s << " " << by << " " << pans[p];
        EXPECT_NEAR(rms(o.r), kRef[k][1], 2e-6) << s << " " << by << " " << pans[p];
        ++k;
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
