// Plan 24: the Drum Pads instrument.
#include <cstdio>
#include <memory>

#include "instrument_test_util.h"
#include "instruments/drum_pads.h"

using namespace insttest;
using musian::AudioBuffer;
using musian::DrumPads;
using musian::Instrument;

namespace {
constexpr int kType = 4;
enum P { kNote, kVol, kPan, kTune, kDecay, kChoke, kSource, kTone, kChar, kStride };
constexpr int kOutput = 16 * kStride, kCount = kOutput + 1;
constexpr float kSamples = 10.f / 15.f;

class DrumPadsTest : public InstrumentTest {
 protected:
  int kit() {
    const int ch = instrument(kType);
    EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.f), 0);
    return ch;
  }
  void pad(int ch, int p, int prm, float v) { param(ch, p * kStride + prm, v); }
  // Pad p plays the file on one layer.
  void sample(int ch, int p, const std::string& path, int layer = 0, float lo = 0.f, float hi = 1.f) {
    pad(ch, p, kSource, kSamples);
    pad(ch, p, kTune, 0.5f);
    EXPECT_EQ(musian_pad_set_layer(eng_, ch, p, layer, path.c_str(), lo, hi), 0);
  }
  std::string dc(float v, int64_t frames, const std::string& name) {
    return wav(frames, [v](int64_t) { return v; }, name);
  }
  std::vector<float> hit(int ch, int p, float vel = 1.f, int64_t frames = 4800) {
    EXPECT_EQ(musian_preview_pad(eng_, ch, p, vel), 0);
    return render(frames);
  }
};

std::shared_ptr<const AudioBuffer> buffer(float v, int64_t frames) {
  auto b = std::make_shared<AudioBuffer>();
  b->channels = 2;
  b->frames = frames;
  b->data.assign(2, std::vector<float>(static_cast<size_t>(frames), v));
  return b;
}

// A Drum Pads instrument on its own, on four buses.
struct Bench {
  DrumPads d{kRate};
  std::vector<float> l[4], r[4];
  Instrument::RenderContext ctx;
  bool render(int n) {
    float *bl[4], *br[4];
    for (int i = 0; i < 4; ++i) {
      l[i].assign(static_cast<size_t>(n), 0.f);
      r[i].assign(static_cast<size_t>(n), 0.f);
      bl[i] = l[i].data();
      br[i] = r[i].data();
    }
    return d.render(bl, br, 4, n, ctx);
  }
  static float top(const std::vector<float>& v) {
    float m = 0;
    for (float x : v) m = std::max(m, std::fabs(x));
    return m;
  }
};
}  // namespace

TEST_F(DrumPadsTest, ApiAndDefaults) {
  ASSERT_EQ(musian_instrument_param_count(kType), kCount);
  const int ch = instrument(kType), synth = musian_add_synth_channel(eng_);
  for (int p = 0; p < 16; ++p) EXPECT_EQ(std::lround(musian_instrument_get(eng_, ch, p * kStride + kNote) * 127), 72 + p);
  const std::string f = dc(0.5f, 1000, "a.wav");
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 0, f.c_str(), 0, 1), 0);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 0, nullptr, 0.2f, 0.5f), 0);   // range only
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 1, nullptr, 0.2f, 0.5f), -4);  // empty layer
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 16, 0, f.c_str(), 0, 1), -4);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 4, f.c_str(), 0, 1), -4);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 0, f.c_str(), 0.5f, 0.5f), -4);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 0, f.c_str(), 0, std::nanf("")), -4);
  EXPECT_EQ(musian_pad_set_layer(eng_, synth, 0, 0, f.c_str(), 0, 1), -4);
  EXPECT_EQ(musian_pad_set_layer(eng_, 999, 0, 0, f.c_str(), 0, 1), -100);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 0, 0, (dir_ / "none.wav").string().c_str(), 0, 1), -1);
  EXPECT_EQ(musian_pad_clear_layer(eng_, ch, 0, 0), 0);
  EXPECT_EQ(musian_pad_clear_layer(eng_, ch, 0, 9), -1);
  EXPECT_EQ(musian_pad_clear_layer(eng_, synth, 0, 0), -1);
  EXPECT_EQ(musian_pad_clear_layer(eng_, 999, 0, 0), -100);
  EXPECT_EQ(musian_pad_set_insert(eng_, ch, 3, 5), 0);
  EXPECT_EQ(musian_pad_set_insert(eng_, ch, 3, -1), 0);
  EXPECT_EQ(musian_pad_set_insert(eng_, ch, 3, -2), -1);
  EXPECT_EQ(musian_pad_set_insert(eng_, ch, 3, 100000), -1);
  EXPECT_EQ(musian_pad_set_insert(eng_, ch, 16, 1), -1);
  EXPECT_EQ(musian_pad_set_insert(eng_, 999, 0, 1), -100);
  EXPECT_EQ(musian_preview_pad(eng_, ch, 16, 1.f), -1);
  EXPECT_EQ(musian_preview_pad(eng_, ch, 0, 1.1f), -1);
  EXPECT_EQ(musian_preview_pad(eng_, synth, 0, 1.f), -1);
  EXPECT_EQ(musian_preview_pad(eng_, 999, 0, 1.f), -100);
}

TEST_F(DrumPadsTest, DefaultKitIsUsableAtOnce) {
  const int ch = kit();
  std::vector<uint64_t> seen;
  for (int p = 0; p < 16; ++p) {
    const auto out = hit(ch, p, 1.f, kRate * 5);
    ASSERT_TRUE(finite(out)) << p;
    std::printf("[ pad %2d ] peak %.2f, rms 100 ms %.3f\n", p, peak(out), rms(out, 0, 4800));
    EXPECT_GT(peak(out), 0.4f) << p;
    EXPECT_LE(peak(out), 1.2f) << p;
    EXPECT_GT(peak(out, 0, 480), 0.05f) << p;             // it starts now
    EXPECT_LT(peak(out, kRate * 9 / 2, kRate * 5), 1e-3f) << p;  // and ends
    double mean = 0;
    for (int64_t f = 0; f < kRate; ++f) mean += out[static_cast<size_t>(f * 2)];
    EXPECT_LT(std::fabs(mean / kRate), 2e-3) << p;
    const uint64_t h = hash(out);
    EXPECT_EQ(std::count(seen.begin(), seen.end(), h), 0) << p;
    seen.push_back(h);
  }
}

TEST_F(DrumPadsTest, KnobExtremesStayFiniteAndBounded) {
  const int ch = kit();
  for (int piece = 0; piece < 10; ++piece)
    for (int bits = 0; bits < 16; ++bits) {
      pad(ch, 0, kSource, static_cast<float>(piece) / 15.f);
      pad(ch, 0, kTune, bits & 1 ? 1.f : 0.f);
      pad(ch, 0, kTone, bits & 2 ? 1.f : 0.f);
      pad(ch, 0, kChar, bits & 4 ? 1.f : 0.f);
      pad(ch, 0, kDecay, bits & 8 ? 1.f : 0.f);
      const auto out = hit(ch, 0, 1.f, 9600);
      ASSERT_TRUE(finite(out)) << piece << "/" << bits;
      EXPECT_GT(peak(out), 0.05f) << piece << "/" << bits;
      EXPECT_LE(peak(out), 1.6f) << piece << "/" << bits;
      musian_stop(eng_);
      render(960);
    }
}

TEST_F(DrumPadsTest, NotesHitTheirPads) {
  const int ch = kit();
  sample(ch, 0, dc(0.2f, 1000, "a.wav"));
  sample(ch, 5, dc(0.4f, 1000, "b.wav"));
  pad(ch, 5, kNote, 40.f / 127.f);
  EXPECT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  EXPECT_NEAR(render(1200)[200], 0.2f, 1e-5f);
  EXPECT_EQ(musian_preview_note(eng_, ch, 40, 1.f), 0);
  EXPECT_NEAR(render(1200)[200], 0.4f, 1e-5f);
  for (int silent : {77, 71, 88}) {  // its old note, and the keys around the pads
    EXPECT_EQ(musian_preview_note(eng_, ch, silent, 1.f), 0);
    EXPECT_EQ(peak(render(1200)), 0.f) << silent;
  }
  EXPECT_EQ(musian_preview_channel(eng_, ch), 0);  // C5, velocity 0.78
  EXPECT_NEAR(render(1200)[200], 0.2f * 0.78f, 1e-5f);
}

TEST_F(DrumPadsTest, VelocityLayers) {
  const int ch = kit();
  sample(ch, 2, dc(0.1f, 1000, "a.wav"), 0, 0.f, 0.5f);
  sample(ch, 2, dc(0.2f, 1000, "b.wav"), 1, 0.5f, 0.8f);
  sample(ch, 2, dc(0.4f, 1000, "c.wav"), 2, 0.8f, 1.f);
  const auto level = [&](float vel) { return hit(ch, 2, vel, 1200)[200] / vel; };
  EXPECT_NEAR(level(0.25f), 0.1f, 1e-5f);
  EXPECT_NEAR(level(0.5f), 0.2f, 1e-5f);  // a shared bound belongs to the upper layer
  EXPECT_NEAR(level(0.79f), 0.2f, 1e-5f);
  EXPECT_NEAR(level(1.f), 0.4f, 1e-5f);
  EXPECT_EQ(musian_pad_set_layer(eng_, ch, 2, 0, nullptr, 0.f, 1.f), 0);  // overlapping layers add up
  EXPECT_NEAR(level(1.f), 0.5f, 1e-5f);
  EXPECT_EQ(musian_pad_clear_layer(eng_, ch, 2, 2), 0);
  EXPECT_NEAR(level(1.f), 0.1f, 1e-5f);
  // The note's own velocity picks the layer, not the tracked gain.
  EXPECT_EQ(musian_channel_misc_param(eng_, ch, 24, 0.f), 0);
  EXPECT_EQ(musian_preview_note(eng_, ch, 74, 0.6f), 0);
  EXPECT_NEAR(render(1200)[200], 0.3f, 1e-5f);
}

TEST_F(DrumPadsTest, SampleTuneDecayVolumePan) {
  const int ch = kit();
  sample(ch, 0, sineWav(500, 24000, "s.wav"));
  auto out = hit(ch, 0, 1.f, 30000);
  EXPECT_NEAR(freq(out, 0, 24000), 500, 0.5);
  EXPECT_NEAR(peak(out, 20000, 24000), 0.5f, 0.01f);  // 0.5: the whole sample
  EXPECT_EQ(peak(out, 24001, 30000), 0.f);
  pad(ch, 0, kTune, 0.75f);  // +12
  EXPECT_NEAR(freq(hit(ch, 0, 1.f, 30000), 0, 11900), 1000, 1);
  pad(ch, 0, kTune, 0.5f);
  pad(ch, 0, kDecay, 0.25f);  // 0.5 s to -60 dB
  out = hit(ch, 0, 1.f, 30000);
  EXPECT_NEAR(20 * std::log10(peak(out, 11950, 12050) / 0.5), -30, 0.7);
  pad(ch, 0, kDecay, 0.5f);
  pad(ch, 0, kVol, 0.4f);
  pad(ch, 0, kPan, 0.f);
  out = hit(ch, 0, 1.f, 30000);
  EXPECT_NEAR(rms(out, 0, 24000, 0), 0.5 * 0.5, 0.005);  // equal power, hard left
  EXPECT_LT(rms(out, 0, 24000, 1), 1e-5);
  pad(ch, 0, kVol, 0.8f);
  pad(ch, 0, kPan, 0.5f);
  param(ch, kOutput, 0.4f);
  EXPECT_NEAR(peak(hit(ch, 0, 1.f, 30000)), 0.25f, 0.005f);
}

TEST_F(DrumPadsTest, ChokeGroupsAreFrameExact) {
  const int ch = kit();
  sample(ch, 0, dc(0.2f, 48000, "a.wav"));
  sample(ch, 1, dc(0.3f, 48000, "b.wav"));
  sample(ch, 2, dc(0.05f, 48000, "c.wav"));
  for (int p : {0, 1}) pad(ch, p, kChoke, 3.f / 16.f);
  // Pad 3 (free) and 1 together, then 1 with 0 on the same frame, both orders.
  ASSERT_EQ(notes(ch, {note(0, 24, 72), note(0, 24, 74), note(24, 24, 73), note(48, 24, 72), note(48, 24, 73)}), 0);
  musian_play(eng_);
  const auto out = render(18000);
  const auto at = [&](int64_t f) { return out[static_cast<size_t>(f * 2)]; };
  EXPECT_NEAR(at(5999), 0.25f, 1e-4f);
  EXPECT_NEAR(at(6000), 0.55f, 5e-3f);        // the choked pad starts its 5 ms fade here
  EXPECT_NEAR(at(6000 + 120), 0.45f, 5e-3f);  // halfway
  EXPECT_NEAR(at(6000 + 241), 0.35f, 1e-4f);
  EXPECT_NEAR(at(12000 + 241), 0.55f, 1e-4f);  // same frame: both sound
}

TEST_F(DrumPadsTest, SwapWhilePlayingFadesAndFreesOnTheControlThread) {
  Bench b;
  auto a = buffer(0.5f, 48000), c = buffer(0.25f, 48000);
  b.d.setParam(0 * kStride + kSource, kSamples);
  b.d.setLayer(0, 0, a, 0, 1);
  EXPECT_GT(a.use_count(), 1);
  b.d.padOn(0, 1.f);
  EXPECT_TRUE(b.render(1000));
  EXPECT_NEAR(b.l[0][999], 0.5f, 1e-5f);
  b.d.setLayer(1, 0, c, 0, 1);  // another pad: this one plays on
  b.render(1000);
  EXPECT_NEAR(b.l[0][999], 0.5f, 1e-5f);
  b.d.setLayer(0, 0, c, 0, 1);
  b.render(100);  // the fade runs over several blocks and kits
  b.d.setLayer(2, 0, c, 0, 1);
  float last = b.l[0][99];
  EXPECT_NEAR(last, 0.5f * 140 / 240, 0.01f);
  EXPECT_FALSE(b.render(1000));
  EXPECT_NEAR(b.l[0][0], last, 0.01f);
  EXPECT_EQ(b.l[0][999], 0.f);
  EXPECT_GT(a.use_count(), 1);  // retired by the audio thread, not freed there
  b.d.flushParams();
  EXPECT_EQ(a.use_count(), 1);
  // Far more edits than the queues hold, without a render: the last one wins.
  for (int i = 0; i < 200; ++i) b.d.setLayer(0, 0, i % 2 ? a : c, 0, 1);
  for (int i = 0; i < 4; ++i) {
    b.render(64);
    b.d.flushParams();
  }
  b.d.padOn(0, 1.f);
  b.render(1000);
  EXPECT_NEAR(b.l[0][999], 0.5f, 1e-5f);
  // Edits on every block while it plays, faster than the fades.
  for (int i = 0; i < 300; ++i) {
    b.d.setLayer(0, 0, i % 2 ? a : c, 0, 1);
    b.d.padOn(0, 1.f);
    b.render(16);
    ASSERT_LE(Bench::top(b.l[0]), 5.f);  // two hits and the 15 or so still fading
  }
  b.d.clearLayer(0, 0);
  for (int i = 0; i < 4; ++i) {
    b.render(1000);
    b.d.flushParams();
  }
  EXPECT_EQ(a.use_count(), 1);
}

TEST_F(DrumPadsTest, TheLastOfManyKitsAlwaysLands) {
  // A 16 x 4 kit loaded between two blocks, then no other call.
  Bench b;
  auto a = buffer(0.5f, 48000);
  for (int p = 0; p < 16; ++p) {
    b.d.setParam(p * kStride + kSource, kSamples);
    for (int k = 0; k < 4; ++k) b.d.setLayer(p, k, a, static_cast<float>(k) / 4, static_cast<float>(k + 1) / 4);
  }
  b.render(512);
  b.d.padOn(15, 1.f);
  EXPECT_TRUE(b.render(512));
  EXPECT_NEAR(b.l[0][511], 0.5f, 0.02f);  // the knobs still settle
}

TEST_F(DrumPadsTest, NoiseIsAsLoudAtEveryRate) {
  // snare, clap, closed hat, open hat, crash, shaker
  for (const int p : {2, 3, 6, 10, 12, 14}) {
    double db[2];
    for (int i = 0; i < 2; ++i) {
      const int rate = i ? 96000 : 48000;
      MusianEngine* e = musian_create(rate);
      const int ch = musian_add_instrument_channel(e, kType);
      double sum = 0;
      for (int hit = 0; hit < 2; ++hit) {
        musian_preview_pad(e, ch, p, 1.f);
        std::vector<float> out(static_cast<size_t>(rate));
        musian_render_offline(e, out.data(), rate / 2);
        sum += bandDb(out, rate, 0.05, 2000, 16000);
        for (int k = 0; k < 2; ++k) musian_render_offline(e, out.data(), rate / 2);
      }
      db[i] = sum / 2;
      musian_destroy(e);
    }
    EXPECT_NEAR(db[1], db[0], 1.2) << p;
  }
}

TEST_F(DrumPadsTest, KitLevelsSitTogether) {
  const int ch = kit();
  double db[16];
  for (int p = 0; p < 16; ++p) {
    const auto out = hit(ch, p, 1.f, kRate * 5);
    EXPECT_LE(peak(out), 1.f) << p;
    db[p] = 20 * std::log10(rms(out, 0, 4800));
  }
  for (const int crash : {12, 15}) EXPECT_NEAR(db[crash], db[2], 1.5) << crash;
}

TEST_F(DrumPadsTest, RimEndsWithoutAStep) {
  const int ch = kit();
  pad(ch, 1, kDecay, 0.f);
  const auto out = hit(ch, 1, 1.f, kRate / 2);
  int64_t end = kRate / 2 - 1;
  while (end > 0 && out[static_cast<size_t>(end * 2)] == 0.f) --end;
  EXPECT_LT(std::fabs(out[static_cast<size_t>(end * 2)]), 1e-4f);
}

TEST_F(DrumPadsTest, PadInserts) {
  Bench b;
  auto a = buffer(0.5f, 48000);
  for (int p : {0, 1}) {
    b.d.setParam(p * kStride + kSource, kSamples);
    b.d.setLayer(p, 0, a, 0, 1);
  }
  b.ctx.insert = 1;
  b.d.setInsert(1, 3);
  b.d.padOn(0, 1.f);
  b.d.padOn(1, 0.5f);
  b.render(1000);
  EXPECT_NEAR(b.l[1][500], 0.5f, 1e-5f);
  EXPECT_NEAR(b.l[3][500], 0.25f, 1e-5f);
  EXPECT_EQ(Bench::top(b.l[0]) + Bench::top(b.l[2]), 0.f);
  b.d.setInsert(1, -1);  // back to the channel's: crossfaded, the sum never dips
  b.render(1000);
  for (size_t f = 0; f < 1000; ++f) ASSERT_NEAR(b.l[1][f] + b.l[3][f], 0.75f, 1e-4f) << f;
  EXPECT_GT(b.l[3][0], 0.2f);
  EXPECT_EQ(b.l[3][600], 0.f);
  const bool only3[4] = {false, false, false, true};
  EXPECT_FALSE(b.d.reaches(only3, 4, 1));
  b.d.setInsert(4, 3);
  b.render(16);
  EXPECT_TRUE(b.d.reaches(only3, 4, 1));
  // A silent pad re-routed starts on its new insert only.
  Bench q;
  q.d.setParam(kSource, kSamples);
  q.d.setLayer(0, 0, a, 0, 1);
  q.render(100);
  q.d.setInsert(0, 2);
  q.render(100);
  q.d.padOn(0, 1.f);
  q.render(1000);
  EXPECT_EQ(Bench::top(q.l[0]), 0.f);
  EXPECT_NEAR(q.l[2][0], 0.5f, 1e-5f);
}

TEST_F(DrumPadsTest, SixteenPadsFourLayersRolling) {
  reopen(200.0);
  const int ch = kit();
  const int layer = musian_add_layer_channel(eng_);
  ASSERT_EQ(musian_set_layer_children(eng_, layer, &ch, 1), 0);
  std::vector<MusianNoteEx> ns;
  for (int p = 0; p < 16; ++p) {
    for (int l = 0; l < 4; ++l)
      sample(ch, p, sineWav(100 + 30 * p + 200 * l, kRate, std::to_string(p) + "_" + std::to_string(l) + ".wav", 0.02f), l);
    for (int i = 0; i < 64; ++i) ns.push_back(note(i * 6, 6, static_cast<uint8_t>(72 + p)));  // 1/64
  }
  ASSERT_EQ(notes(ch, ns), 0);
  musian_play(eng_);
  render(9600);
  const auto t0 = std::chrono::steady_clock::now();
  const auto out = render(512 * 50, {512});
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 50;
  std::printf("[ bench ] drum pads, 16 pads x 4 layers at 1/64, 512 frames (whole engine): %.3f ms/block\n", ms);
  EXPECT_TRUE(finite(out));
  EXPECT_LT(peak(out), 16 * 4 * 0.02f * 3.1f);
  EXPECT_LT(ms, 20.0);
  Bench b;  // at most two hits of a pad sound at once
  for (int p = 0; p < 16; ++p) b.d.setParam(p * kStride + kSource, 8.f / 15.f);
  for (int i = 0; i < 50; ++i) {
    for (int p = 0; p < 16; ++p) b.d.padOn(p, 1.f);
    b.render(900);
    EXPECT_LE(b.d.activeVoices(), 32);
  }
}

TEST_F(DrumPadsTest, ChannelRemovedWhileLoading) {
  const std::string f = sineWav(300, kRate * 20, "long.wav");
  for (int i = 0; i < 6; ++i) {
    const int ch = kit();
    int r = 1;
    std::thread load([&] { r = musian_pad_set_layer(eng_, ch, 0, 0, f.c_str(), 0, 1); });
    std::this_thread::sleep_for(std::chrono::milliseconds(i * 5));
    EXPECT_EQ(musian_remove_channel(eng_, ch), 0);
    load.join();
    EXPECT_TRUE(r == 0 || r == -100) << r;
    render(4800);
  }
}

TEST_F(DrumPadsTest, ExportSeesTheLastKitWithoutAnyRender) {
  const int ch = kit();
  const std::string a = dc(0.1f, 2000, "a.wav"), b = dc(0.3f, 2000, "b.wav");
  for (int i = 0; i < 25; ++i) sample(ch, 0, i % 2 ? a : b);  // the last is b
  ASSERT_EQ(notes(ch, {note(0, 24, 72)}), 0);
  const wavtest::Wav w = exportWav(1, true);
  ASSERT_TRUE(w.ok);
  EXPECT_NEAR(w.floats[200], 0.3f, 1e-5f);
}

TEST_F(DrumPadsTest, StopAndRemovalFade) {
  const int ch = kit();
  sample(ch, 0, dc(0.5f, kRate * 4, "a.wav"));
  for (int i = 0; i < 2; ++i) {
    hit(ch, 0, 1.f, 3000);
    if (i == 0) musian_stop(eng_);
    else musian_remove_channel(eng_, ch);
    const auto out = render(4800);
    EXPECT_GT(out[0], 0.45f);
    EXPECT_LT(maxStep(out, 0, 4800), 0.01f);
    EXPECT_EQ(peak(out, 500, 4800), 0.f);
  }
}

TEST_F(DrumPadsTest, DeterministicWithEverything) {
  const std::string f = sineWav(400, 20000, "s.wav");
  expectDeterministic([&] {
    const int a = instrument(kType), b = instrument(kType);
    sample(a, 2, f, 0, 0.f, 0.6f);
    sample(a, 2, f, 1, 0.4f, 1.f);
    pad(a, 2, kDecay, 0.3f);
    pad(b, 0, kSource, 1.f / 15.f);
    EXPECT_EQ(musian_pad_set_insert(eng_, a, 0, 4), 0);
    busyPattern(a, b);
  });
}
