// Live notes (plan 30) through the C API: note on with no known length, note
// off, panic; what a key does equals the same note in the pattern, and nothing
// keeps sounding once it is let go.
#include <map>
#include <random>
#include <set>

#include "instrument_test_util.h"

using namespace insttest;

namespace {

class LiveNotesTest : public InstrumentTest {
 protected:
  static constexpr int kTick = 250;  // frames at 120 BPM
  void misc(int ch, int p, float v) { ASSERT_EQ(musian_channel_misc_param(eng_, ch, p, v), 0) << p; }
  int channel(int kind) {
    if (kind > 0) return instrument(kind);
    const int ch = musian_add_channel(eng_, sineWav(330, 200000, "tone.wav", 0.3f).c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  void on(int ch, int pitch, float v = 0.8f) { ASSERT_EQ(musian_live_note_on(eng_, ch, pitch, v), 0); }
  void off(int ch, int pitch) { ASSERT_EQ(musian_live_note_off(eng_, ch, pitch), 0); }
  std::vector<MusianMidiEvent> poll() {
    std::vector<MusianMidiEvent> out(5000);
    const int n = musian_midi_poll(eng_, out.data(), static_cast<int>(out.size()));
    EXPECT_GE(n, 0);
    out.resize(static_cast<size_t>(std::max(0, n)));
    return out;
  }
  static void append(std::vector<float>& a, const std::vector<float>& b) { a.insert(a.end(), b.begin(), b.end()); }
  void expectSilent(int64_t settle = 200000) {
    render(settle);
    EXPECT_EQ(peak(render(48000)), 0.f);
  }
  static void expectSame(const std::vector<float>& a, const std::vector<float>& b) {
    ASSERT_EQ(a.size(), b.size());
    for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << "frame " << i / 2;
  }

  // Keys (start and length in ticks) played live and the same notes in the
  // pattern give one render, bit for bit.
  struct Key {
    int at, len, pitch;
  };
  void expectAsSequenced(const std::function<int()>& setup, const std::vector<Key>& keys, std::initializer_list<int> blocks) {
    constexpr int64_t kLen = 90000;
    reopen();
    int ch = setup();
    std::vector<MusianNoteEx> ns;
    for (const Key& k : keys) ns.push_back(note(k.at, k.len, static_cast<uint8_t>(k.pitch), 0.8f));
    ASSERT_EQ(notes(ch, ns), 0);
    musian_play(eng_);
    const std::vector<float> want = render(kLen, blocks);
    ASSERT_GT(peak(want), 0.01f);

    reopen();
    ch = setup();
    // A note of n frames is released by the last of them.
    std::multimap<int64_t, std::pair<bool, int>> script;
    for (const Key& k : keys) {
      script.insert({int64_t{k.at} * kTick, {true, k.pitch}});
      script.insert({int64_t{k.at + k.len} * kTick - 1, {false, k.pitch}});
    }
    musian_play(eng_);
    std::vector<float> got;
    int64_t pos = 0;
    for (const auto& [at, key] : script) {
      append(got, render(at - pos, blocks));
      pos = at;
      if (key.first) on(ch, key.second);
      else off(ch, key.second);
    }
    append(got, render(kLen - pos, blocks));
    expectSame(got, want);
  }
};

}  // namespace

TEST_F(LiveNotesTest, EveryInstrumentPlaysAsTheSameNoteInThePattern) {
  for (int kind = 0; kind <= 4; ++kind)
    for (int block : {64, 509, 4096}) {
      SCOPED_TRACE(std::to_string(kind) + " / " + std::to_string(block));
      expectAsSequenced([&] { return channel(kind); }, {{0, 40, 72}, {20, 70, 76}, {130, 10, 79}}, {block});
    }
}

TEST_F(LiveNotesTest, NoteOffEndsTheHeldKindsAndOneShotsRing) {
  for (int kind = 0; kind <= 4; ++kind) {
    SCOPED_TRACE(kind);
    reopen();
    const int ch = channel(kind);
    if (kind == 4) param(ch, 4, 1.f);  // the kick piece rings longer
    on(ch, 72);
    render(4800);
    off(ch, 72);
    EXPECT_GT(peak(render(478)), 0.f);
    render(4);
    if (kind == 0 || kind == 3) EXPECT_EQ(peak(render(480)), 0.f);  // released over 10 ms
    if (kind == 2 || kind == 4) EXPECT_GT(peak(render(480)), 0.01f);
  }
}

TEST_F(LiveNotesTest, MonoSynthGlidesBackToTheHeldKey) {
  expectAsSequenced(
      [&] {
        const int ch = channel(1);
        EXPECT_EQ(musian_synth_param(eng_, ch, 40, 1.f), 0);  // mono
        EXPECT_EQ(musian_synth_param(eng_, ch, 41, 0.3f), 0);  // glide
        return ch;
      },
      {{0, 200, 60}, {40, 40, 67}, {60, 60, 72}}, {509});
}

// Misc settings: a key is held for as long as it is down, then its echoes and
// its shifted end follow; the arpeggiator runs over the keys down.
TEST_F(LiveNotesTest, NoteFxPlaysAsSequenced) {
  const std::vector<std::vector<std::pair<int, float>>> settings = {
      {{5, 0.3f}},                                     // time shift
      {{4, 0.5f}},                                     // gate
      {{13, 3.f}, {14, 2.f}, {15, 0.7f}, {19, 3.f}},   // echo
      {{13, 4.f}, {14, 0.f}, {19, 5.f}},               // fat mode
      {{5, 0.4f}, {13, 2.f}, {14, 1.3f}, {15, 0.8f}},  // shift + echo
      {{7, 1.f}, {8, 0.7f}, {10, 2.f}},                // arp
      {{7, 5.f}, {8, 0.5f}, {13, 2.f}, {14, 1.5f}},    // random arp + echo
      {{4, 0.6f}, {5, 0.2f}, {13, 2.f}, {14, 0.4f}},
  };
  for (int kind : {0, 1, 3})
    for (size_t s = 0; s < settings.size(); ++s) {
      SCOPED_TRACE(std::to_string(kind) + " / " + std::to_string(s));
      expectAsSequenced(
          [&] {
            const int ch = channel(kind);
            for (const auto& [p, v] : settings[s]) misc(ch, p, v);
            return ch;
          },
          {{0, 100, 72}, {30, 20, 76}, {110, 60, 79}}, {509});
    }
}

TEST_F(LiveNotesTest, HeldThroughLoopAndSeek) {
  for (int kind : {0, 1, 3}) {
    SCOPED_TRACE(kind);
    reopen();
    const int ch = channel(kind);
    if (kind == 0) {  // loops while held
      ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 1, 1.f), 0);
    }
    ASSERT_EQ(musian_set_pattern_length(eng_, 1), 0);  // 6000 frames
    musian_play(eng_);
    on(ch, 72);
    render(40000);
    EXPECT_GT(peak(render(4800)), 0.01f);
    ASSERT_EQ(musian_seek(eng_, 3000), 0);
    render(20000);
    EXPECT_GT(peak(render(4800)), 0.01f);
    off(ch, 72);
    expectSilent();
    const auto ev = poll();
    ASSERT_EQ(ev.size(), 2u);
    EXPECT_EQ(ev[0].type, MUSIAN_MIDI_NOTE_ON);
    EXPECT_EQ(ev[1].type, MUSIAN_MIDI_NOTE_OFF);
    EXPECT_EQ(ev[0].note, ev[1].note);
    EXPECT_EQ(ev[1].clock - ev[0].clock, 40000 + 4800 + 20000 + 4800);
    EXPECT_EQ(ev[1].forced, 0);
  }
}

TEST_F(LiveNotesTest, HeldArpeggioGoesOnAfterASeek) {
  const int ch = channel(1);
  misc(ch, 7, 1.f);
  misc(ch, 8, 1.f);
  musian_play(eng_);
  on(ch, 72);
  render(20000);
  ASSERT_EQ(musian_seek(eng_, 1000), 0);
  render(30000);
  EXPECT_GT(peak(render(12000)), 0.01f);
  off(ch, 72);
  expectSilent();
}

// The note-off finds its voices whatever became of the layer.
TEST_F(LiveNotesTest, LayerEditedWhileHeld) {
  const int a = channel(1), b = channel(3);
  const int layer = musian_add_layer_channel(eng_);
  const int kids[] = {a, b};
  ASSERT_EQ(musian_set_layer_children(eng_, layer, kids, 2), 0);
  on(layer, 72);
  EXPECT_GT(peak(render(4800)), 0.01f);
  ASSERT_EQ(musian_set_layer_children(eng_, layer, kids, 0), 0);
  render(4800);
  off(layer, 72);
  expectSilent();
}

TEST_F(LiveNotesTest, StopPanicAndRemovalLetGo) {
  for (int how = 0; how < 4; ++how) {
    SCOPED_TRACE(how);
    reopen();
    const int ch = channel(1);
    misc(ch, 13, 5.f);  // echoes
    misc(ch, 14, 4.f);
    musian_play(eng_);
    on(ch, 60);
    on(ch, 64);
    render(30000);
    if (how == 0) musian_stop(eng_);
    if (how == 1) ASSERT_EQ(musian_live_panic(eng_), 0);
    if (how == 2) ASSERT_EQ(musian_remove_channel(eng_, ch), 0);
    if (how == 3) exportWav(1, true);
    expectSilent();
    musian_live_note_off(eng_, ch, 60);  // the keys come up later
    musian_live_note_off(eng_, ch, 64);
    render(1000);
    const auto ev = poll();
    ASSERT_EQ(ev.size(), 4u);
    std::set<int> open;
    for (const auto& e : ev) {
      if (e.type == MUSIAN_MIDI_NOTE_ON) open.insert(e.note);
      else EXPECT_EQ(open.erase(e.note), 1u);
      EXPECT_EQ(e.forced, e.type == MUSIAN_MIDI_NOTE_OFF ? 1 : 0);
    }
    EXPECT_TRUE(open.empty());
  }
}

// More keys than voices, and the same key again and again.
TEST_F(LiveNotesTest, StolenVoicesAndRepeatedKeys) {
  for (int kind = 0; kind <= 4; ++kind) {
    SCOPED_TRACE(kind);
    reopen();
    const int ch = channel(kind);
    for (int p = 30; p < 90; ++p) on(ch, p, 0.2f);
    for (int i = 0; i < 5; ++i) {
      on(ch, 72);
      render(300);
    }
    for (int p = 30; p < 90; ++p) off(ch, p);
    expectSilent(400000);
    int depth = 0;
    for (const auto& e : poll()) depth += e.type == MUSIAN_MIDI_NOTE_ON ? 1 : -1;
    EXPECT_EQ(depth, 0);
  }
}

// More keys than the engine keeps: the oldest is let go, none is forgotten.
TEST_F(LiveNotesTest, MoreKeysThanItHolds) {
  const int chans[] = {channel(3), channel(3), channel(3)};
  for (int ch : chans)
    for (int p = 0; p < 128; ++p) on(ch, p, 0.1f);
  render(1000);
  int depth = 0, forced = 0;
  for (const auto& e : poll()) {
    depth += e.type == MUSIAN_MIDI_NOTE_ON ? 1 : -1;
    forced += e.forced;
  }
  EXPECT_EQ(depth, 256);
  EXPECT_EQ(forced, 128);
  for (int ch : chans)
    for (int p = 0; p < 128; ++p) off(ch, p);
  expectSilent();
  for (const auto& e : poll()) depth += e.type == MUSIAN_MIDI_NOTE_ON ? 1 : -1;
  EXPECT_EQ(depth, 0);
}

TEST_F(LiveNotesTest, OverflowDropsCountsAndNeverSticks) {
  const int ch = channel(1);
  on(ch, 50);
  render(100);
  int refused = 0;
  for (int i = 0; i < 3000; ++i) {  // nothing renders: the queue fills
    refused += musian_live_note_on(eng_, ch, 60 + i % 20, 0.5f) != 0;
    if (i % 7 != 0) musian_live_note_off(eng_, ch, 60 + i % 20);
  }
  musian_live_note_off(eng_, ch, 50);  // lost
  EXPECT_GT(refused, 0);
  EXPECT_GT(musian_midi_dropped(eng_), 1000);
  expectSilent();
  int depth = 0;
  for (const auto& e : poll()) depth += e.type == MUSIAN_MIDI_NOTE_ON ? 1 : -1;
  EXPECT_EQ(depth, 0);
  on(ch, 60);  // and it plays on
  EXPECT_GT(peak(render(4800)), 0.01f);
  off(ch, 60);
  expectSilent();
}

TEST_F(LiveNotesTest, UnreadEventsReportALossOnce) {
  const int ch = channel(3);
  for (int i = 0; i < 5000; ++i) {
    on(ch, 60);
    off(ch, 60);
    render(1);
  }
  auto ev = poll();
  EXPECT_LT(ev.size(), 4096u);
  render(1);
  ev = poll();
  ASSERT_EQ(ev.size(), 1u);
  EXPECT_EQ(ev[0].type, MUSIAN_MIDI_LOST);
  on(ch, 60);
  render(1);
  ev = poll();
  ASSERT_EQ(ev.size(), 1u);
  EXPECT_EQ(ev[0].type, MUSIAN_MIDI_NOTE_ON);
}

// An export neither holds keys down now nor hears those played meanwhile.
TEST_F(LiveNotesTest, NothingReachesAnExport) {
  const auto setup = [&] {
    const int ch = channel(1);
    misc(ch, 13, 2.f);
    EXPECT_EQ(notes(ch, {note(0, 60, 72), note(100, 60, 76)}), 0);
    return ch;
  };
  setup();
  const wavtest::Wav clean = exportWav(1, true, "clean.wav");
  reopen();
  const int ch = setup();
  musian_play(eng_);
  on(ch, 48);
  on(ch, 55);
  render(20000);
  const std::string path = (dir_ / "live.wav").string();
  ASSERT_EQ(musian_export_start(eng_, path.c_str(), 2, 2, 1, 1, 0), 0);
  for (int i = 0; musian_export_state(eng_) == 1 && i < 60000; ++i) {
    musian_live_note_on(eng_, ch, 40 + i % 30, 1.f);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  const wavtest::Wav live = wavtest::read(path);
  ASSERT_TRUE(clean.ok && live.ok);
  EXPECT_EQ(clean.floats, live.floats);
  musian_stop(eng_);
  for (int p = 40; p < 70; ++p) musian_live_note_off(eng_, ch, p);  // the last may have come after the export
  expectSilent();
}

TEST_F(LiveNotesTest, StampsFollowTheLoopAndThePasses) {
  const int ch = channel(3);
  on(ch, 60);
  render(100);
  ASSERT_EQ(musian_set_pattern_length(eng_, 4), 0);  // 24000 frames
  musian_play(eng_);
  render(1000);
  on(ch, 61);
  render(22999);
  on(ch, 62);  // the frame before the wrap
  render(1);
  on(ch, 63);  // the wrap itself
  render(24500);
  on(ch, 64);
  render(10);
  ASSERT_EQ(musian_seek(eng_, 7000), 0);
  on(ch, 65);
  render(10);
  musian_stop(eng_);
  render(10);
  std::vector<MusianMidiEvent> ev;
  for (const auto& e : poll())
    if (e.type == MUSIAN_MIDI_NOTE_ON) ev.push_back(e);
  ASSERT_EQ(ev.size(), 6u);
  const int64_t frame[] = {0, 1000, 23999, 0, 500, 7000};
  const int state[] = {0, 1, 1, 1, 1, 1};
  const int pass[] = {0, 0, 0, 1, 2, 3};
  for (size_t i = 0; i < ev.size(); ++i) {
    SCOPED_TRACE(i);
    EXPECT_EQ(ev[i].frame, frame[i]);
    EXPECT_EQ(ev[i].state, state[i]);
    if (i) EXPECT_EQ(ev[i].pass - ev[1].pass, pass[i]);
    EXPECT_NEAR(ev[i].tick, static_cast<double>(frame[i]) / kTick, 1e-9);
    EXPECT_EQ(ev[i].pattern, 1);
    EXPECT_EQ(ev[i].channel, ch);
    EXPECT_EQ(ev[i].device, 0);
    EXPECT_EQ(ev[i].data, 60 + static_cast<int>(i));
  }
}

TEST_F(LiveNotesTest, StampsFollowTheTempoMap) {
  const int ch = channel(3);
  const MusianTempoPoint pts[] = {{0, 120, 0}, {384, 60, 0}, {768, 200, 1}};
  ASSERT_EQ(musian_set_tempo_map(eng_, pts, 3), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  int64_t pos = 0;
  for (int64_t at : {12345, 100000, 300000, 600001}) {
    render(at - pos);
    pos = at;
    on(ch, 60);
    render(1);
    ++pos;
    double tick = -1;
    int64_t frame = -1;
    for (const auto& e : poll())
      if (e.type == MUSIAN_MIDI_NOTE_ON) {
        tick = e.tick;
        frame = e.frame;
        EXPECT_EQ(e.pattern, 0);
      }
    EXPECT_EQ(frame, at);
    EXPECT_NEAR(tick, musian_frame_to_tick(eng_, at), 1e-6);
  }
}

TEST_F(LiveNotesTest, RejectsBadArguments) {
  const int ch = channel(1);
  EXPECT_EQ(musian_live_note_on(nullptr, ch, 60, 1.f), -1);
  EXPECT_EQ(musian_live_note_on(eng_, ch, 128, 1.f), -1);
  EXPECT_EQ(musian_live_note_on(eng_, ch, 60, 1.5f), -1);
  EXPECT_EQ(musian_live_note_on(eng_, ch, 60, NAN), -1);
  EXPECT_EQ(musian_live_note_on(eng_, 999, 60, 1.f), -100);
  EXPECT_EQ(musian_live_note_off(eng_, ch, -1), -1);
  EXPECT_EQ(musian_midi_poll(eng_, nullptr, 4), -1);
}

// Whatever happens while keys go up and down, once they are up all is silent
// and every note-on had one note-off.
TEST_F(LiveNotesTest, RandomSessionsNeverStick) {
  for (unsigned seed = 1; seed <= 12; ++seed) {
    SCOPED_TRACE(seed);
    reopen();
    std::mt19937 rng(seed);
    const auto dice = [&](int n) { return static_cast<int>(rng() % static_cast<unsigned>(n)); };
    std::vector<int> chans = {channel(0), channel(1), channel(3)};
    const int layer = musian_add_layer_channel(eng_);
    ASSERT_EQ(musian_set_layer_children(eng_, layer, chans.data(), 3), 0);
    chans.push_back(layer);
    ASSERT_EQ(musian_set_pattern_length(eng_, 3), 0);
    for (int i = 0; i < 400; ++i) {
      const int ch = chans[static_cast<size_t>(dice(static_cast<int>(chans.size())))];
      switch (dice(14)) {
        case 0: case 1: case 2: case 3: musian_live_note_on(eng_, ch, 55 + dice(12), 0.5f); break;
        case 4: case 5: case 6: musian_live_note_off(eng_, ch, 55 + dice(12)); break;
        case 7: musian_seek(eng_, dice(18000)); break;
        case 8: dice(2) ? void(musian_play(eng_)) : musian_stop(eng_); break;
        case 9: musian_channel_misc_param(eng_, ch, 7, static_cast<float>(dice(2) * dice(4))); break;
        case 10:
          musian_channel_misc_param(eng_, ch, 13, static_cast<float>(dice(4)));
          musian_channel_misc_param(eng_, ch, 14, static_cast<float>(dice(5)));
          break;
        case 11: musian_channel_misc_param(eng_, ch, 5, dice(2) ? 0.4f : 0.f); break;
        case 12: musian_set_bpm(eng_, 60 + dice(200)); break;
        case 13:
          if (dice(10) == 0) {
            musian_remove_channel(eng_, chans[1]);
            chans[1] = channel(1);
          } else {
            musian_set_layer_children(eng_, layer, chans.data(), dice(4));
          }
          break;
      }
      render(dice(3000));
    }
    for (int ch : chans)
      for (int p = 55; p < 67; ++p) musian_live_note_off(eng_, ch, p);
    expectSilent(300000);
    std::set<int> open;
    for (const auto& e : poll()) {
      if (e.type == MUSIAN_MIDI_NOTE_ON) EXPECT_TRUE(open.insert(e.note).second);
      if (e.type == MUSIAN_MIDI_NOTE_OFF) EXPECT_EQ(open.erase(e.note), 1u);
    }
    EXPECT_TRUE(open.empty());
    if (HasFailure()) return;
  }
}
