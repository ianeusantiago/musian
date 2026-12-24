// Plan 24: goldens of the Musian Synth and of the sampler's INS processing,
// recorded before the instrument interface; the refactor must not move a bit.
#include "instrument_test_util.h"
#include "synth/synth_params.h"

using namespace insttest;
namespace sp = musian::synth;

namespace {

class InstrumentRefactor : public InstrumentTest {
 protected:
  void synth(int ch, int p, float v) { ASSERT_EQ(musian_synth_param(eng_, ch, p, v), 0) << p; }
  void misc(int ch, int p, float v) { ASSERT_EQ(musian_channel_misc_param(eng_, ch, p, v), 0) << p; }
  void ins(int ch, int t, int p, float v) { ASSERT_EQ(musian_channel_ins_param(eng_, ch, t, p, v), 0) << t << "," << p; }
  void sampler(int ch, int p, float v) { ASSERT_EQ(musian_channel_sampler_param(eng_, ch, p, v), 0) << p; }

  // Notes using every per-note property.
  std::vector<MusianNoteEx> score() {
    std::vector<MusianNoteEx> ns = {note(0, 60, 72, 0.9f), note(0, 90, 76, 0.7f),   slideNote(30, 24, 79),
                                    note(96, 70, 65, 0.8f), portaNote(130, 60, 81), note(200, 40, 60, 0.5f),
                                    note(240, 100, 55),     note(300, 60, 90, 0.4f)};
    ns[1].color = 3;
    ns[3].pan = -0.6f;
    ns[3].fine_pitch = 0.37f;
    ns[5].mod_x = -0.4f;
    ns[5].mod_y = 0.5f;
    ns[6].release = 0.9f;
    return ns;
  }
  int synthChannel(bool mono) {
    const int ch = musian_add_synth_channel(eng_);
    EXPECT_GT(ch, 0);
    synth(ch, sp::kOsc2Level, 0.6f);
    synth(ch, sp::kOsc2Wave, sp::normChoice(sp::kWaveTriangle, sp::kWaveCount));
    synth(ch, sp::kOsc2Detune, 0.5f);
    synth(ch, sp::kOsc3Level, 0.3f);
    synth(ch, sp::kOsc3Coarse, 0.75f);
    synth(ch, sp::kOsc3Pan, 0.2f);
    synth(ch, sp::kFilterCutoff, 0.6f);
    synth(ch, sp::kFilterRes, 0.4f);
    synth(ch, sp::kFilterEnvAmt, 0.7f);
    synth(ch, sp::kLfoAmount, 0.3f);
    synth(ch, sp::kLfoTarget, sp::normChoice(sp::kTargetPitch, sp::kTargetCount));
    synth(ch, sp::kLfoTempo, 1.f);
    if (mono) synth(ch, sp::kMono, 1.f);
    synth(ch, sp::kGlide, 0.4f);
    EXPECT_EQ(notes(ch, score()), 0);
    return ch;
  }
  void noteFx(int ch) {
    misc(ch, 0, 0.2f);   // level pan
    misc(ch, 1, 0.8f);   // level volume
    misc(ch, 7, 3);      // arp up-down
    misc(ch, 8, 2.f);
    misc(ch, 11, 5);
    misc(ch, 13, 3);     // echoes
    misc(ch, 14, 1.5f);
    misc(ch, 16, 0.5f);
    misc(ch, 17, 1);
    misc(ch, 20, 0.3f);  // key -> volume
    misc(ch, 21, -0.4f);
  }
  int samplerChannel(int filterType) {
    const int ch = musian_add_channel(eng_, sineWav(261.63, 40000, "s" + std::to_string(filterType) + ".wav").c_str());
    EXPECT_GT(ch, 0);
    for (int t = 1; t <= 4; ++t) {
      ins(ch, t, 0, 1);  // envelope on
      ins(ch, t, 1, 0.1f);
      ins(ch, t, 2, 0.15f);
      ins(ch, t, 3, 0.2f);
      ins(ch, t, 4, 0.25f);
      ins(ch, t, 5, 0.6f);
      ins(ch, t, 6, 0.2f);
      ins(ch, t, 7, 0.4f);
      ins(ch, t, 8, -0.3f);
      ins(ch, t, 10, t == 2 ? -0.5f : 0.3f);
    }
    for (int t = 0; t <= 4; ++t) {
      ins(ch, t, 20, t == 1 ? -0.4f : 0.25f);
      ins(ch, t, 21, 0.6f);
      ins(ch, t, 22, 0.1f);
      ins(ch, t, 23, 0.2f);
      ins(ch, t, 24, static_cast<float>(t % 3));
      ins(ch, t, 25, t == 3 ? 1.f : 0.f);
      ins(ch, t, 26, t == 0 || t == 4 ? 1.f : 0.f);
    }
    ins(ch, 5, 0, 0.7f);
    ins(ch, 5, 1, 0.3f);
    ins(ch, 5, 2, static_cast<float>(filterType));
    sampler(ch, 1, 1);  // loop
    sampler(ch, 2, 0.2f);
    sampler(ch, 3, 0.9f);
    EXPECT_EQ(notes(ch, score()), 0);
    return ch;
  }
  int automate(int kind, int a, int b, int track) {
    const int id = musian_automation_create(eng_, kind, a, b, 0);
    EXPECT_GT(id, 0);
    const float t[] = {0, 100, 250, 384}, v[] = {0.2f, 0.9f, 0.4f, 0.7f};
    EXPECT_EQ(musian_automation_set_points(eng_, id, t, v, nullptr, nullptr, 4), 0);
    EXPECT_GT(musian_add_automation_clip(eng_, track, id, 0, 96000, 0), 0);
    return id;
  }
};

}  // namespace

TEST_F(InstrumentRefactor, SynthPolyWithNoteProps) {
  synthChannel(false);
  musian_play(eng_);
  EXPECT_EQ(hash(render(150000, {509, 64, 1000, 7})), 0x685e620e2c35aa17ull);
}

TEST_F(InstrumentRefactor, SynthMonoWithNoteFx) {
  const int ch = synthChannel(true);
  noteFx(ch);
  musian_play(eng_);
  EXPECT_EQ(hash(render(150000, {333, 4096})), 0x893941024673bd03ull);
}

TEST_F(InstrumentRefactor, SynthLiveEdits) {  // reroute, mute, knobs, stop, removal, preview
  const int ch = synthChannel(false);
  uint64_t h = 0;
  const auto more = [&](int64_t n) { h = h * 31 + hash(render(n)); };
  musian_play(eng_);
  more(10000);
  musian_route_channel(eng_, ch, 3);
  more(3000);
  musian_set_channel_mute(eng_, ch, 1);
  more(2000);
  musian_set_channel_mute(eng_, ch, 0);
  synth(ch, sp::kFilterCutoff, 0.9f);
  synth(ch, sp::kGlide, 0.1f);
  more(30000);
  musian_stop(eng_);
  more(9000);
  musian_preview_note(eng_, ch, 64, 0.8f);
  more(5000);
  musian_remove_channel(eng_, ch);
  more(3000);
  EXPECT_EQ(h, 0x3cfa8a942781cdcull);
}

TEST_F(InstrumentRefactor, SamplerInsEveryFilterType) {
  uint64_t h = 0;
  for (int type = 0; type < 8; ++type) {
    reopen(133.0);
    samplerChannel(type);
    musian_play(eng_);
    h = h * 31 + hash(render(100000, {509, 77, 2048}));
  }
  EXPECT_EQ(h, 0x8c43e0c32c783180ull);
}

TEST_F(InstrumentRefactor, SamplerInsWithNoteFxPortaAndCuts) {
  const int a = samplerChannel(5), b = samplerChannel(1);
  noteFx(a);
  misc(a, 18, -0.3f);
  misc(a, 22, 0.4f);
  misc(a, 27, 0.5f);
  sampler(b, 12, 1);
  sampler(b, 13, 120);
  sampler(b, 10, 2);
  sampler(a, 14, 2);
  sampler(b, 15, 2);
  sampler(b, 9, 60);
  musian_play(eng_);
  EXPECT_EQ(hash(render(150000, {509, 64, 1000})), 0x9e670cc790fe3d83ull);
}

TEST_F(InstrumentRefactor, AutomatedSongExport) {
  const int s = synthChannel(false), a = samplerChannel(3);
  noteFx(a);
  const int track = musian_add_track(eng_);
  ASSERT_GT(musian_add_pattern_clip(eng_, track, 1, 0, 96000, 0), 0);
  automate(0, s, 0, track);
  automate(2, s, 0, track);
  automate(6, s, sp::kFilterCutoff, track);
  automate(11, s, 0, track);
  automate(1, a, 0, track);
  automate(2, a, 0, track);
  automate(8, a, 0, track);
  automate(9, a, 0, track);
  automate(12, a, 0, track);
  musian_set_song_mode(eng_, 1);
  musian_play(eng_);
  EXPECT_EQ(hash(render(96000, {509, 31})), 0x167fd5ed968332b6ull);
  const wavtest::Wav w = exportWav(0, false);
  ASSERT_TRUE(w.ok);
  // The range alone, then with its tail (re-recorded: it holds the last automated values).
  EXPECT_EQ(hash({w.floats.begin(), w.floats.begin() + 96000 * 2}), 0xcfcfae0d1de340eull);
  EXPECT_EQ(hash(w.floats), 0xf4f8a09923e620afull);
}
