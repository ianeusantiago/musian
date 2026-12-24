// Notes, slides, porta, cuts, arp and echo in time order: the render depends
// neither on the block size nor on whether it is an export.
#include "instrument_test_util.h"

using namespace insttest;

namespace {

class NoteOrder : public InstrumentTest {
 protected:
  void misc(int ch, int p, float v) { ASSERT_EQ(musian_channel_misc_param(eng_, ch, p, v), 0) << p; }
  void sampler(int ch, int p, float v) { ASSERT_EQ(musian_channel_sampler_param(eng_, ch, p, v), 0) << p; }
  void arp(int ch, int dir, float speed) {
    misc(ch, 7, static_cast<float>(dir));
    misc(ch, 8, speed);
    misc(ch, 10, 2);
  }
  void echo(int ch, int count, float steps) {
    misc(ch, 13, static_cast<float>(count));
    misc(ch, 14, steps);
  }
  void steps(int ch, std::initializer_list<int> at) {
    for (int i : at) ASSERT_EQ(musian_set_step(eng_, ch, i, 1), 0);
  }
  // Every channel kind: the sampler (0), then the instruments by type.
  int channel(int kind) {
    if (kind > 0) return instrument(kind);
    const int ch = musian_add_channel(eng_, sineWav(330, 60000, "tone.wav", 0.3f).c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }

  // Renders `frames` from Play in blocks of 64, 333, 512, 1024 and 4096; all
  // equal, and equal to the export of `range` (1 pattern, 0 song) as far as it
  // goes. Every engine exports first: its state is as fresh as an export's.
  void expectOneRender(const std::function<void()>& setup, int64_t frames, int range = 1) {
    std::vector<float> first;
    for (int block : {64, 333, 512, 1024, 4096}) {
      reopen(bpm_);
      setup();
      if (HasFatalFailure()) return;
      ASSERT_EQ(musian_set_song_mode(eng_, range == 0), 0);
      const wavtest::Wav w = exportWav(range, true);
      ASSERT_TRUE(w.ok);
      musian_play(eng_);
      const std::vector<float> out = render(frames, {block});
      ASSERT_GT(peak(out), 0.01f);
      ASSERT_LE(w.floats.size(), out.size());
      for (size_t i = 0; i < w.floats.size(); ++i) ASSERT_EQ(out[i], w.floats[i]) << "export, block " << block << ", frame " << i / 2;
      if (first.empty()) first = out;
      for (size_t i = 0; i < out.size(); ++i) ASSERT_EQ(out[i], first[i]) << "block " << block << ", frame " << i / 2;
    }
  }
  double bpm_ = 120.0;
};

}  // namespace

// Steps used to be scheduled before the piano-roll notes of the same block, so
// a porta note could glide from a step that plays after it.
TEST_F(NoteOrder, PortaAmongStepsAndNotes) {
  for (int kind = 0; kind <= 3; ++kind) {
    SCOPED_TRACE(kind);
    expectOneRender(
        [&] {
          const int ch = channel(kind);
          if (kind == 2) param(ch, 9, 1.f);  // the kick follows the key
          steps(ch, {1, 3, 9, 13});
          ASSERT_EQ(notes(ch, {note(0, 20, 60), portaNote(20, 30, 67), portaNote(68, 40, 79), slideNote(80, 24, 62),
                               note(200, 20, 55), portaNote(214, 40, 72), portaNote(310, 60, 84)}),
                    0);
        },
        200000);
  }
}

// Echoes and arp notes used to follow every sequencer note of their block.
TEST_F(NoteOrder, PortaAmongEchoesAndArp) {
  for (int kind = 0; kind <= 4; ++kind) {
    SCOPED_TRACE(kind);
    expectOneRender(
        [&] {
          const int ch = channel(kind), other = channel(kind);
          echo(ch, 4, 1.3f);
          misc(ch, 19, 3);
          arp(other, 3, 0.7f);
          echo(other, 2, 0.45f);
          for (int c : {ch, other}) {
            steps(c, {2, 5, 11});
            MusianNoteEx soft = note(96, 60, 72, 0.4f);
            ASSERT_EQ(notes(c, {note(0, 60, 74), note(0, 100, 77, 0.6f), portaNote(29, 50, 79), soft, note(96, 90, 76, 0.9f),
                                portaNote(131, 80, 84), slideNote(140, 30, 72), portaNote(290, 80, 73)}),
                      0);
          }
        },
        200000);
  }
}

// Voice caps, mono, the channel's own porta and cut groups look at the voices
// as they are at the note's frame, not at the start of its block.
TEST_F(NoteOrder, SamplerCapsMonoCutsAndLayers) {
  expectOneRender(
      [&] {
        const int a = channel(0), b = channel(0), c = channel(0);
        sampler(a, 10, 2);  // two voices
        sampler(b, 11, 1);  // mono, porta 80 ms
        sampler(b, 12, 1);
        sampler(b, 13, 80);
        sampler(b, 14, 1);  // b cuts c
        sampler(c, 15, 1);
        echo(c, 3, 0.4f);
        ASSERT_EQ(notes(a, {note(0, 90, 72), note(10, 14, 76), note(26, 90, 79), note(100, 90, 60), note(104, 3, 64), note(108, 60, 67)}), 0);
        ASSERT_EQ(notes(b, {note(5, 60, 60), note(7, 60, 72), note(9, 60, 66), note(200, 60, 80), note(203, 60, 61)}), 0);
        ASSERT_EQ(notes(c, {note(0, 90, 72), note(199, 90, 75)}), 0);
        const int layer = musian_add_layer_channel(eng_);
        const int kids[] = {c, a, b};
        ASSERT_EQ(musian_set_layer_children(eng_, layer, kids, 3), 0);
        MusianStepEx s = step(70, 0.7f, 5);
        s.shift = 0.8f;
        ASSERT_EQ(musian_set_step_ex(eng_, layer, 15, &s), 0);  // wraps
        ASSERT_EQ(musian_set_step_ex(eng_, layer, 6, &s), 0);
      },
      200000);
}

// More voices than the sampler has: each steal starts at its note's frame.
TEST_F(NoteOrder, StealingStartsAtTheNote) {
  expectOneRender(
      [&] {
        const int ch = channel(0);
        std::vector<MusianNoteEx> ns;
        for (int i = 0; i < 180; ++i) ns.push_back(note(i * 2, 6 + i % 9, static_cast<uint8_t>(48 + i * 7 % 40), 0.05f));
        ASSERT_EQ(notes(ch, ns), 0);
        for (int i = 0; i < 16; ++i) ASSERT_EQ(musian_set_step(eng_, ch, i, 1), 0);
        echo(ch, 10, 0.33f);
      },
      200000);
}

TEST_F(NoteOrder, TempoMapPatternClipsAndLoop) {
  for (int kind : {0, 1, 3}) {
    SCOPED_TRACE(kind);
    expectOneRender(
        [&] {
          const int ch = channel(kind);
          ASSERT_EQ(musian_set_pattern_length(eng_, 5), 0);
          arp(ch, 1, 0.61f);
          echo(ch, 2, 1.7f);
          steps(ch, {1, 4});
          ASSERT_EQ(notes(ch, {note(0, 30, 60), portaNote(26, 40, 72), portaNote(101, 15, 67)}), 0);
          const MusianTempoPoint map[] = {{0, 90, 0}, {200, 210, 0}, {380, 75, 1}};
          ASSERT_EQ(musian_set_tempo_map(eng_, map, 3), 0);
          const int t1 = musian_add_track(eng_), t2 = musian_add_track(eng_);
          ASSERT_GT(musian_add_pattern_clip(eng_, t1, 1, 0, 90000, 700), 0);
          ASSERT_GT(musian_add_pattern_clip(eng_, t2, 1, 31111, 60000, 0), 0);
          ASSERT_EQ(musian_set_loop(eng_, 12345, 91111, 1), 0);
        },
        230000, 0);
  }
}

// A very short pattern wraps many times inside one block.
TEST_F(NoteOrder, ShortPatternAtHighTempo) {
  bpm_ = 520.0;
  expectOneRender(
      [&] {
        const int ch = channel(0), syn = channel(1);
        ASSERT_EQ(musian_set_pattern_length(eng_, 1), 0);
        for (int c : {ch, syn}) {
          steps(c, {0});
          ASSERT_EQ(notes(c, {note(3, 9, 60), portaNote(11, 30, 79)}), 0);
          echo(c, 3, 2.6f);
        }
      },
      50000);
}

// More events than one collection holds: the block is cut, nothing is lost.
TEST_F(NoteOrder, MoreEventsThanTheBufferHolds) {
  bpm_ = 500.0;
  expectOneRender(
      [&] {
        const int ch = channel(0), syn = channel(1);
        ASSERT_EQ(musian_set_pattern_length(eng_, 2), 0);
        for (int c : {ch, syn}) {
          std::vector<MusianNoteEx> ns;
          for (int i = 0; i < 4000; ++i) ns.push_back(note(i % 48, 1 + i % 5, static_cast<uint8_t>(40 + i % 50), 0.01f));
          ASSERT_EQ(notes(c, ns), 0);
        }
      },
      12000);
}

// Everything that has its own state per block at once: pads routed to far
// inserts, track delay, pre and post-fader sends, effects, many idle inserts,
// an audio clip, a tempo map, send automation, and a file being previewed.
TEST_F(NoteOrder, InstrumentsThroughTheWholeMixer) {
  for (const bool song : {false, true}) {
    SCOPED_TRACE(song);
    expectOneRender(
        [&] {
          const int pads = channel(4), kick = channel(2), tri = channel(3), syn = channel(1), smp = channel(0);
          ASSERT_EQ(musian_pad_set_insert(eng_, pads, 0, 64), 0);
          ASSERT_EQ(musian_pad_set_insert(eng_, pads, 2, 40), 0);
          ASSERT_EQ(musian_pad_set_insert(eng_, pads, 6, 0), 0);
          ASSERT_EQ(notes(pads, {note(0, 10, 72), note(3, 10, 78), note(24, 10, 74), note(97, 10, 72), note(97, 10, 76),
                                 note(301, 10, 74), note(302, 10, 78)}),
                    0);
          steps(kick, {0, 4, 9, 13});
          ASSERT_EQ(notes(tri, {note(0, 60, 60), portaNote(41, 60, 67), slideNote(60, 30, 64), note(200, 100, 55)}), 0);
          ASSERT_EQ(notes(syn, {note(7, 60, 48), portaNote(50, 90, 55)}), 0);
          arp(syn, 1, 0.7f);
          echo(tri, 3, 1.3f);
          steps(smp, {2, 7});
          ASSERT_EQ(musian_route_channel(eng_, pads, 33), 0);
          ASSERT_EQ(musian_route_channel(eng_, kick, 34), 0);
          ASSERT_EQ(musian_route_channel(eng_, tri, 5), 0);
          ASSERT_EQ(musian_route_channel(eng_, smp, 50), 0);
          ASSERT_EQ(musian_set_insert_delay(eng_, 34, 13.37f), 0);
          ASSERT_EQ(musian_set_insert_delay(eng_, 64, 211.f), 0);
          ASSERT_EQ(musian_mixer_send(eng_, 40, 63, 0.7f, 0), 0);
          ASSERT_EQ(musian_set_send_pre(eng_, 40, 63, 1), 0);
          ASSERT_EQ(musian_mixer_send(eng_, 5, 63, 0.5f, 0), 0);
          ASSERT_EQ(musian_fx_set(eng_, 63, 0, 3), 0);
          ASSERT_EQ(musian_fx_set(eng_, 5, 2, 2), 0);
          ASSERT_EQ(musian_set_insert_volume(eng_, 40, 0.3f), 0);
          const int track = musian_add_track(eng_);
          ASSERT_GT(musian_load_clip(eng_, track, sineWav(110, 50000, "clip.wav", 0.2f).c_str(), 7001), 0);
          ASSERT_EQ(musian_route_track(eng_, track, 62), 0);
          if (song) {
            const MusianTempoPoint map[] = {{0, 97, 0}, {150, 170, 0}};
            ASSERT_EQ(musian_set_tempo_map(eng_, map, 2), 0);
            ASSERT_GT(musian_add_pattern_clip(eng_, track, 1, 1234, 90000, 0), 0);
            const int send = musian_automation_create(eng_, 15, 5, 63, 0);
            ASSERT_GT(send, 0);
            const float at[] = {0.f, 300.f}, to[] = {0.1f, 0.9f}, tension[] = {0.f, 0.f};
            const int curve[] = {0, 0};
            ASSERT_EQ(musian_automation_set_points(eng_, send, at, to, tension, curve, 2), 0);
            ASSERT_GT(musian_add_automation_clip(eng_, track, send, 5000, 80000, 0), 0);
          }
          ASSERT_EQ(musian_preview_file(eng_, sineWav(440, 90000, "listen.wav").c_str(), 0.f), 0);
        },
        150000, song ? 0 : 1);
  }
}
