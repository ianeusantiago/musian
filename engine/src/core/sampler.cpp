#include "core/sampler.h"

#include <algorithm>
#include <cmath>

#include "synth/lfo.h"

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
}

Sampler::Sampler(int sampleRate)
    : sampleRate_(std::max(1, sampleRate)), fadeFrames_(std::max(1, sampleRate / 100)) {}

namespace {
// Declick modes 0..5: (in, out) ramp in ms. Transient's 10 ms attack ramp only
// applies when the voice starts inside the sample (start offset > 0).
constexpr int kDeclickInMs[6] = {0, 0, 10, 20, 100, 200};
constexpr int kDeclickOutMs[6] = {0, 10, 10, 20, 100, 200};
}  // namespace

void Sampler::trigger(int channelId, int offset, double rate, float gain, int64_t lengthFrames,
                      const SamplerParams* params, float panOff, float modXOff, float modYOff,
                      const NoteExtra* extra) {
  static const SamplerParams kDefaults{};
  static const NoteExtra kNoExtra{};
  const NoteExtra& x = extra ? *extra : kNoExtra;
  const SamplerParams& p = params ? *params : kDefaults;
  offset = std::max(0, offset);
  // A voice that already sounds before `offset` (started in an earlier block,
  // or earlier in this one) is the one a cut/steal at `offset` reaches.
  auto before = [offset](const Voice& v) { return !v.fresh || v.delay < offset; };

  // Porta: the channel's latest voice (even fading) is where the glide starts.
  const Voice* latest = nullptr;
  for (const Voice& v : voices_)
    if (v.on && v.channelId == channelId && (!latest || v.age > latest->age)) latest = &v;
  const double prevRate = latest ? latest->rate * latest->glide * latest->bend : 0.0;

  // Per-channel cap (mono = 1): the oldest still-playing voices release.
  const int cap = p.mono ? 1 : p.maxVoices;
  if (cap > 0) {
    for (int guard = 0; guard < kMaxVoices * 2; ++guard) {
      Voice* oldest = nullptr;
      int count = 0;
      for (Voice& v : voices_) {
        // Voices starting at this same frame count too (a chord): the newest win.
        if (!v.on || v.releasing || v.cutAt >= 0 || v.channelId != channelId) continue;
        if (v.fresh && v.delay > offset) continue;
        ++count;
        if (!oldest || v.age < oldest->age) oldest = &v;
      }
      if (count < cap || !oldest) break;
      if (oldest->fresh && oldest->delay == offset) oldest->on = false;  // never sounded: drop
      else cutAtFrame(*oldest, offset);
    }
  }
  // Cut groups: this note-on cuts every voice whose channel is cut by its group.
  if (p.cutGroup > 0)
    for (Voice& v : voices_)
      if (v.on && !v.releasing && v.cutBy == p.cutGroup && before(v)) cutAtFrame(v, offset);

  Voice* oldest = nullptr;
  Voice* freeSlot = nullptr;
  int active = 0;
  for (Voice& v : voices_) {
    if (!v.on) {
      if (!freeSlot) freeSlot = &v;
      continue;
    }
    if (v.releasing) continue;
    ++active;
    if (!oldest || v.age < oldest->age) oldest = &v;
  }
  if (active >= kMaxVoices && oldest) release(*oldest, fadeFrames_);
  if (!freeSlot) {
    // Every slot busy (stolen voices still fading): hard-cut the oldest fading one.
    for (Voice& v : voices_)
      if (v.releasing && (!freeSlot || v.age < freeSlot->age)) freeSlot = &v;
  }
  if (!freeSlot) return;
  Voice& nv = *freeSlot;
  nv = Voice{};
  nv.on = true;
  nv.channelId = channelId;
  nv.delay = offset;
  nv.age = ++counter_;
  nv.rate = (std::isfinite(rate) && rate > 0.0) ? rate : 1.0;
  nv.gain = std::isfinite(gain) ? std::max(0.f, gain) : 0.f;
  nv.noteLeft = std::max<int64_t>(0, lengthFrames);
  nv.held = nv.noteLeft > 0;
  nv.fresh = true;
  nv.startFrac = std::clamp(p.startOffset, 0.f, 1.f);
  nv.reverse = p.reverse;
  nv.dir = p.reverse ? -1 : 1;
  nv.cutBy = p.cutBy;
  nv.cutGroup = p.cutGroup;
  nv.panOff = std::isfinite(panOff) ? panOff : 0.f;
  nv.modXOff = std::isfinite(modXOff) ? modXOff : 0.f;
  nv.modYOff = std::isfinite(modYOff) ? modYOff : 0.f;
  const int mode = std::clamp(p.declick, 0, 5);
  nv.outFrames = mode == 1 ? fadeFrames_ : static_cast<int>(int64_t{kDeclickOutMs[mode]} * sampleRate_ / 1000);
  const int inMs = (mode == 2 && nv.startFrac <= 0.f) ? 0 : kDeclickInMs[mode];
  nv.attackLeft = nv.attackTotal = static_cast<int>(int64_t{inMs} * sampleRate_ / 1000);
  nv.color = x.color;
  nv.relMul = std::isfinite(x.releaseMul) && x.releaseMul > 0.f ? x.releaseMul : 1.f;
  if (x.porta) {  // per-note porta replaces the channel's (never a double glide)
    if (x.portaFrames > 0 && std::isfinite(x.portaRatio) && x.portaRatio > 0.0 && x.portaRatio != 1.0) {
      nv.glide = x.portaRatio;
      nv.glideMul = std::pow(nv.glide, -1.0 / x.portaFrames);
      nv.glideLeft = x.portaFrames;
    }
  } else if (p.porta && p.slideMs > 0.f && prevRate > 0.0 && prevRate != nv.rate) {
    const int total = std::max(1, static_cast<int>(static_cast<double>(p.slideMs) * sampleRate_ / 1000.0));
    nv.glide = prevRate / nv.rate;
    nv.glideMul = std::pow(nv.glide, -1.0 / total);
    nv.glideLeft = total;
  }
  // A cutting voice triggered earlier in this block at a later frame (the
  // triggers arrived out of time order) still cuts this one at its frame.
  if (p.cutBy > 0)
    for (const Voice& v : voices_)
      if (&v != &nv && v.on && v.fresh && v.delay > offset && v.cutGroup == p.cutBy) cutAtFrame(nv, v.delay);
}

void Sampler::slide(int channelId, int color, int offset, double rate, int64_t frames) {
  if (nSlides_ >= kMaxSlides || !std::isfinite(rate) || !(rate > 0.0)) return;
  Slide sl{channelId, color, std::max(0, offset), rate, std::max<int64_t>(1, frames)};
  int i = nSlides_++;
  for (; i > 0 && slides_[static_cast<size_t>(i - 1)].at > sl.at; --i) slides_[static_cast<size_t>(i)] = slides_[static_cast<size_t>(i - 1)];
  slides_[static_cast<size_t>(i)] = sl;
}

namespace {
using Env = InsEnvState;
constexpr double kShortSec = 2.0;  // delay/hold, LFO delay/attack (Musian Synth)
constexpr double kLongSec = 10.0;  // attack/decay/release

// Per block INS constants of one voice's channel.
struct InsBlock {
  bool any = false;
  bool envOn[InsParams::kTargets]{};
  double envInc[InsParams::kTargets][7]{};  // per stage 1..6: progress per frame (>= 1: instant)
  bool lfoOn[InsParams::kTargets]{};
  double lfoInc[InsParams::kTargets]{};
  double lfoD[InsParams::kTargets]{}, lfoA[InsParams::kTargets]{};
  bool filter = false;
  float baseX = 1.f, baseY = 0.f;
};

double stageFrames(float v, double maxSec, bool tempo, double fpb, int sr) {
  const double t = maxSec * static_cast<double>(v) * v * v;
  return tempo ? (fpb > 0.0 ? t * fpb : 0.0) : t * sr;
}
double incOf(double frames) { return frames >= 1.0 ? 1.0 / frames : 2.0; }

double lfoHzOf(const InsLfo& l, double fpb, int sr) {
  if (!l.tempo) return 0.05 * std::pow(400.0, static_cast<double>(l.speed));
  if (!(fpb > 0.0)) return 0.0;
  const double bars = 8.0 * std::pow(128.0, -static_cast<double>(l.speed));
  return sr / (bars * 4.0 * fpb);
}

// Tension: p^(2^(3t)); t = 0 is linear, any t is monotonic.
double warp(double p, float t) { return t == 0.f ? p : std::pow(p, std::exp2(3.0 * static_cast<double>(t))); }

void envStart(Env& e, const InsBlock& b, int t) {
  e.level = e.from = 0.f;
  e.pos = 0.0;
  e.stage = b.envInc[t][1] < 1.0 ? 1 : 2;
}
void envOff(Env& e) {
  if (e.stage < 1 || e.stage > 5) return;
  e.from = e.level;
  e.pos = 0.0;
  e.stage = 6;
}
void envStep(Env& e, const InsEnvelope& p, const double* inc) {
  const float sus = std::clamp(p.sustain, 0.f, 1.f);
  switch (e.stage) {
    case 1:
      e.pos += inc[1];
      if (e.pos >= 1.0) {
        e.stage = 2;
        e.pos = 0.0;
        e.from = e.level;
      }
      break;
    case 2:
      e.pos += inc[2];
      e.level = e.from + (1.f - e.from) * static_cast<float>(warp(std::min(e.pos, 1.0), p.attackTension));
      if (e.pos >= 1.0) {
        e.level = 1.f;
        e.pos = 0.0;
        e.stage = inc[3] < 1.0 ? 3 : 4;
      }
      break;
    case 3:
      e.level = 1.f;
      e.pos += inc[3];
      if (e.pos >= 1.0) {
        e.pos = 0.0;
        e.stage = 4;
      }
      break;
    case 4:
      e.pos += inc[4];
      e.level = sus + (1.f - sus) * static_cast<float>(1.0 - warp(std::min(e.pos, 1.0), p.decayTension));
      if (e.pos >= 1.0) {
        e.level = sus;
        e.stage = 5;
      }
      break;
    case 5: e.level = sus; break;
    case 6:
      e.pos += inc[6];
      e.level = e.from * static_cast<float>(1.0 - warp(std::min(e.pos, 1.0), p.releaseTension));
      if (e.pos >= 1.0) {
        e.level = 0.f;
        e.stage = 7;
      }
      break;
    default: e.level = 0.f; break;
  }
}
void wrap(double& ph) { ph -= std::floor(ph); }
}  // namespace

Sampler::ChanPhase* Sampler::chanPhase(int channel, bool create) {
  for (int i = 0; i < nPhases_; ++i)
    if (phases_[static_cast<size_t>(i)].channel == channel) return &phases_[static_cast<size_t>(i)];
  if (!create || nPhases_ >= kMaxPhaseChannels) return nullptr;
  ChanPhase& c = phases_[static_cast<size_t>(nPhases_++)];
  c = ChanPhase{};
  c.channel = channel;
  return &c;
}

void Sampler::stopAll() {
  for (Voice& v : voices_) v.on = false;
  nSlides_ = 0;
  nPhases_ = 0;
}

namespace {
const Channel* findIn(const PatternSnapshot* s, int id) {
  if (!s) return nullptr;
  for (const Channel& c : s->channels)
    if (c.id == id) return &c;
  return nullptr;
}
}  // namespace

bool Sampler::render(const PatternSnapshot& snap, float* outL, float* outR, int n,
                     const PatternSnapshot* prev) {
  float* const bl[1] = {outL};
  float* const br[1] = {outR};
  return render(snap, bl, br, 1, n, prev);
}

bool Sampler::render(const PatternSnapshot& snap, float* const* busL, float* const* busR,
                     int buses, int n, const PatternSnapshot* prev) {
  bool needPrev = false;
  buses = std::max(1, buses);
  bool anySolo = false;
  for (const Channel& c : snap.channels) anySolo = anySolo || c.solo || c.soloEff;
  // Drop global LFO phase slots of channels that left the snapshot.
  for (int i = 0; i < nPhases_;) {
    if (findIn(&snap, phases_[static_cast<size_t>(i)].channel)) {
      ++i;
      continue;
    }
    phases_[static_cast<size_t>(i)] = phases_[static_cast<size_t>(nPhases_ - 1)];
    --nPhases_;
  }
  if (playing_)  // global LFO phase slots exist before any voice reads them
    for (const Channel& c : snap.channels)
      for (const InsLfo& l : c.sampler.ins.lfo)
        if (l.global && l.amount != 0.f) {
          chanPhase(c.id, true);
          break;
        }
  for (Voice& v : voices_) {
    if (!v.on) continue;
    const Channel* ch = findIn(&snap, v.channelId);
    bool orphan = false;
    if (!ch) {
      ch = findIn(prev, v.channelId);  // removed: fade out from the old buffer
      orphan = ch != nullptr;
    }
    const AudioBuffer* b = ch ? ch->buffer.get() : nullptr;
    if (!b || b->channels < 1 || b->data.empty()) {
      v.on = false;  // unknown (or empty) channel: nothing to read
      continue;
    }
    if (orphan && !v.releasing) release(v, fadeFrames_);
    const bool stereo = b->channels > 1 && b->data.size() > 1;
    const float* srcL = b->data[0].data();
    const float* srcR = stereo ? b->data[1].data() : srcL;
    int64_t avail = std::min<int64_t>(b->frames, static_cast<int64_t>(b->data[0].size()));
    if (stereo) avail = std::min<int64_t>(avail, static_cast<int64_t>(b->data[1].size()));
    if (v.buf && v.buf != b && v.bufFrames > 0)  // stretched buffer swapped in
      v.pos = v.pos * static_cast<double>(avail) / static_cast<double>(v.bufFrames);
    v.buf = b;
    v.bufFrames = avail;
    if (!v.placed) {
      v.placed = true;
      const double start = static_cast<double>(v.startFrac) * static_cast<double>(avail);
      v.pos = v.reverse ? std::max(0.0, static_cast<double>(avail) - 1.0 - start) : start;
    }
    // Loop region (live settings), at least kLoopMin frames, inside the buffer.
    const SamplerParams& sp = ch->sampler;
    constexpr int64_t kLoopMin = 64;
    bool loop = sp.loopOn && avail >= kLoopMin;
    double ls = 0, le = 0, ll = 0, xfLen = 0;
    if (loop) {
      int64_t a0 = static_cast<int64_t>(std::clamp(static_cast<double>(sp.loopStart), 0.0, 1.0) * avail);
      int64_t a1 = static_cast<int64_t>(std::clamp(static_cast<double>(sp.loopEnd), 0.0, 1.0) * avail);
      if (a1 - a0 < kLoopMin) {
        a1 = std::min(avail, a0 + kLoopMin);
        a0 = a1 - kLoopMin;
      }
      ls = static_cast<double>(a0);
      le = static_cast<double>(a1);
      ll = le - ls;
      // Wrap crossfade: blends toward the frame one loop length away, which
      // must exist (before loopStart going forward, after loopEnd backward).
      xfLen = sp.pingPong ? 0.0 : static_cast<double>(std::min<int64_t>(64, v.dir > 0 ? a0 : avail - a1));
    }
    // Mute/solo silence a voice but let it run on (FL behaviour), ramped.
    const bool audible = !ch->mute && !(anySolo && !ch->solo && !ch->soloEff);
    const float target = audible ? 1.f : 0.f;
    if (v.mix < 0.f) v.mix = target;
    const float step = 1.f / static_cast<float>(fadeFrames_);
    float volume = ch->volume, panIn = ch->pan;
    double rateMul = sp.pitchCents != 0.f ? std::exp2(static_cast<double>(sp.pitchCents) / 1200.0) : 1.0;
    for (int m = 0; m < nMods_; ++m)
      if (mods_[m].channel == ch->id) {
        volume = mods_[m].volume;
        panIn = mods_[m].pan;
        rateMul = mods_[m].rate;
        break;
      }
    double rate = v.rate * rateMul;
    float modX = -1.f, modY = -1.f;
    float lvlPan = ch->misc.levelPan, lvlVol = ch->misc.levelVol;
    float lvlX = ch->misc.levelModX, lvlY = ch->misc.levelModY;
    for (int m = 0; m < nMods_; ++m)
      if (mods_[m].channel == ch->id) {
        modX = mods_[m].modX;
        modY = mods_[m].modY;
        if (mods_[m].hasLevels) {
          lvlPan = mods_[m].levelPan;
          lvlVol = mods_[m].levelVol;
          lvlX = mods_[m].levelModX;
          lvlY = mods_[m].levelModY;
        }
        break;
      }
    // Misc levels and per-voice offsets: skipped at their defaults (bit-identical).
    if (lvlVol != 1.f) volume *= lvlVol;
    if (lvlPan != 0.f) panIn += lvlPan;
    if (v.panOff != 0.f) panIn += v.panOff;
    // INS (envelopes, LFOs, filter), live from the snapshot. Unused: skipped,
    // so the default path is unchanged bit for bit.
    const InsParams& ip = sp.ins;
    InsBlock ib;
    ib.baseX = modX >= 0.f ? modX : ip.modX;
    ib.baseY = modY >= 0.f ? modY : ip.modY;
    if (lvlX != 0.f || v.modXOff != 0.f) ib.baseX = std::clamp(ib.baseX + lvlX + v.modXOff, 0.f, 1.f);
    if (lvlY != 0.f || v.modYOff != 0.f) ib.baseY = std::clamp(ib.baseY + lvlY + v.modYOff, 0.f, 1.f);
    for (int t = 0; t < InsParams::kTargets; ++t) {
      const InsEnvelope& e = ip.env[static_cast<size_t>(t)];
      const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
      ib.envOn[t] = t != InsParams::kPan && e.on;
      ib.lfoOn[t] = l.amount != 0.f;
      ib.any = ib.any || ib.envOn[t] || ib.lfoOn[t];
    }
    ib.filter = v.filterOn || ip.filterType != 0 || ib.baseX < 1.f || ib.baseY > 0.f ||
                (ib.envOn[InsParams::kModX] && ip.env[InsParams::kModX].amount != 0.f) ||
                (ib.envOn[InsParams::kModY] && ip.env[InsParams::kModY].amount != 0.f) ||
                ib.lfoOn[InsParams::kModX] || ib.lfoOn[InsParams::kModY];
    ib.any = ib.any || ib.filter;
    for (const Env& e : v.env) ib.any = ib.any || (e.stage != 0 && e.stage != 7);
    ChanPhase* cp = nullptr;
    if (ib.any) {
      const double fpb = framesPerBeat_;
      for (int t = 0; t < InsParams::kTargets; ++t) {
        const InsEnvelope& e = ip.env[static_cast<size_t>(t)];
        const float len[7] = {0.f, e.delay, e.attack, e.hold, e.decay, 0.f, e.release};
        const double mx[7] = {0, kShortSec, kLongSec, kShortSec, kLongSec, 0, kLongSec};
        for (int st = 1; st < 7; ++st) ib.envInc[t][st] = incOf(stageFrames(len[st], mx[st], e.tempo, fpb, sampleRate_));
        // The volume release is never shorter than the declick-out ramp
        // (declick "none" keeps an instant release).
        if (t == InsParams::kVolume)
          ib.envInc[t][6] = incOf(std::max(stageFrames(e.release, kLongSec, e.tempo, fpb, sampleRate_) *
                                               static_cast<double>(v.relMul),
                                           static_cast<double>(v.outFrames)));
        const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
        ib.lfoInc[t] = lfoHzOf(l, fpb, sampleRate_) / sampleRate_;
        ib.lfoD[t] = stageFrames(l.delay, kShortSec, false, fpb, sampleRate_);
        ib.lfoA[t] = stageFrames(l.attack, kShortSec, false, fpb, sampleRate_);
      }
      if (!v.lfoInit) cp = chanPhase(ch->id, false);
    }
    const float smooth = 1.f - std::exp(-1.f / (0.002f * static_cast<float>(sampleRate_)));
    const int ftype = std::clamp(ip.filterType, 0, 7);
    double pan = std::isfinite(panIn) ? std::clamp(static_cast<double>(panIn), -1.0, 1.0) : 0.0;
    const double a = (pan + 1.0) * kPi / 4.0;
    const double k = static_cast<double>(volume) * std::sqrt(2.0);
    const float gL = static_cast<float>(k * std::cos(a));
    const float gR = static_cast<float>(k * std::sin(a));
    const int toBus = std::clamp(ch->insert, 0, buses - 1);
    if (v.bus < 0) {
      v.bus = toBus;
    } else if (toBus != v.bus) {
      v.prevBus = v.bus;  // a re-route mid-fade restarts from the current bus
      v.bus = toBus;
      v.xfade = fadeFrames_;
    }
    float* outL = busL[v.bus];
    float* outR = busR[v.bus];
    float* oldL = busL[v.prevBus];
    float* oldR = busR[v.prevBus];

    int f = std::min(v.delay, n);
    v.delay -= f;
    // Slides reaching this voice (sounding at their frame), in time order.
    std::array<int, kMaxSlides> mySl;
    int nMy = 0, si = 0;
    for (int i = 0; i < nSlides_; ++i) {
      const Slide& sl = slides_[static_cast<size_t>(i)];
      if (sl.channel == v.channelId && sl.color == v.color && sl.at >= f && sl.at < n) mySl[static_cast<size_t>(nMy++)] = i;
    }
    const double end = static_cast<double>(avail);
    const int64_t last = avail - 1;
    auto read = [&](double pos, float& l, float& r) {
      int64_t i0 = static_cast<int64_t>(pos);
      i0 = std::clamp<int64_t>(i0, 0, last);
      const int64_t i1 = std::min(i0 + 1, last);
      const float fr = static_cast<float>(std::clamp(pos - static_cast<double>(i0), 0.0, 1.0));
      l = srcL[i0] + (srcL[i1] - srcL[i0]) * fr;
      r = srcR[i0] + (srcR[i1] - srcR[i0]) * fr;
    };
    for (; f < n && v.on; ++f) {
      if (v.dir > 0 ? !(v.pos < end) : !(v.pos >= 0.0)) {
        v.on = false;
        break;
      }
      for (; si < nMy && slides_[static_cast<size_t>(mySl[static_cast<size_t>(si)])].at == f; ++si) {
        if (v.releasing) continue;
        const Slide& sl = slides_[static_cast<size_t>(mySl[static_cast<size_t>(si)])];
        // Fold any running porta glide / slide into the rate, then bend.
        v.rate *= (v.glideLeft > 0 ? v.glide : 1.0) * v.bend;
        v.glide = 1.0;
        v.glideLeft = 0;
        v.bend = 1.0;
        v.bendEnd = sl.rate;
        v.bendMul = std::pow(sl.rate / v.rate, 1.0 / static_cast<double>(sl.frames));
        v.bendLeft = sl.frames;
        rate = v.rate * rateMul;
      }
      if (v.cutAt >= 0 && f >= v.cutAt) {  // cut group / voice cap release
        v.cutAt = -1;
        if (!v.releasing) release(v, fadeFrames_);
      }
      if (v.noteLeft > 0 && --v.noteLeft == 0) {  // note-off
        v.held = false;
        if (ib.any)
          for (Env& e : v.env) envOff(e);
        if (!v.releasing && !(ib.any && ib.envOn[InsParams::kVolume])) {
          if (v.outFrames <= 0) {
            v.on = false;
            break;
          }
          release(v, v.outFrames);
        }
      }
      if (v.mix < target) v.mix = std::min(target, v.mix + step);
      else if (v.mix > target) v.mix = std::max(target, v.mix - step);
      float g = v.mix;
      if (v.releasing) {
        if (v.fadeLeft <= 0) {
          v.on = false;
          break;
        }
        g *= static_cast<float>(v.fadeLeft) / static_cast<float>(v.fadeTotal + 1);
        --v.fadeLeft;
      }
      if (v.attackLeft > 0) {
        g *= static_cast<float>(v.attackTotal - v.attackLeft + 1) / static_cast<float>(v.attackTotal + 1);
        --v.attackLeft;
      }
      g *= v.gain;
      float cL = gL, cR = gR;
      double pitchOct = 0.0;
      float tx = 0.f, ty = 0.f;
      if (ib.any) {
        if (!v.lfoInit) {  // onset: start the envelopes and LFO phases
          v.lfoInit = true;
          for (int t = 0; t < InsParams::kTargets; ++t) {
            if (ib.envOn[t]) envStart(v.env[static_cast<size_t>(t)], ib, t);
            double ph = 0.0;
            if (ip.lfo[static_cast<size_t>(t)].global && cp) {
              ph = cp->phase[static_cast<size_t>(t)];
              for (int i = 0; i < f; ++i) {
                ph += ib.lfoInc[t];
                wrap(ph);
              }
            }
            v.lfoPhase[static_cast<size_t>(t)] = ph;
          }
        }
        float envL[InsParams::kTargets] = {0, 0, 0, 0, 0};
        float lfoV[InsParams::kTargets] = {0, 0, 0, 0, 0};  // amount * ramp * value
        float rampV[InsParams::kTargets] = {0, 0, 0, 0, 0};  // |amount| * ramp
        for (int t = 0; t < InsParams::kTargets; ++t) {
          Env& e = v.env[static_cast<size_t>(t)];
          if (ib.envOn[t] && e.stage == 0) {  // switched on mid-note: sustain
            e.stage = 5;
            e.level = std::clamp(ip.env[static_cast<size_t>(t)].sustain, 0.f, 1.f);
          }
          if (e.stage != 0) envStep(e, ip.env[static_cast<size_t>(t)], ib.envInc[t]);
          envL[t] = ib.envOn[t] ? e.level : 0.f;
          if (ib.lfoOn[t]) {
            const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
            const double age = static_cast<double>(v.insFrames);
            const double ramp = age < ib.lfoD[t] ? 0.0 : ib.lfoA[t] < 1.0 ? 1.0 : std::min(1.0, (age - ib.lfoD[t]) / ib.lfoA[t]);
            synth::Lfo osc{v.lfoPhase[static_cast<size_t>(t)]};
            lfoV[t] = l.amount * static_cast<float>(ramp) * osc.value(std::clamp(l.shape, 0, 2));
            rampV[t] = std::fabs(l.amount) * static_cast<float>(ramp);
          }
          v.lfoPhase[static_cast<size_t>(t)] += ib.lfoInc[t];
          wrap(v.lfoPhase[static_cast<size_t>(t)]);
        }
        ++v.insFrames;
        if (ib.envOn[InsParams::kVolume]) {
          if (v.env[InsParams::kVolume].stage == 7) {  // release finished: the voice ends
            v.on = false;
            break;
          }
          g *= envL[InsParams::kVolume];
        }
        if (ib.lfoOn[InsParams::kVolume]) {
          // Depth d = |amount| * ramp, value l (amount's sign applied):
          // factor 1 - d (1 - l) / 2, in [1 - d, 1].
          g *= 1.f - (rampV[InsParams::kVolume] - lfoV[InsParams::kVolume]) / 2.f;
        }
        if (ib.lfoOn[InsParams::kPan]) {
          const double pp = std::clamp(pan + static_cast<double>(lfoV[InsParams::kPan]), -1.0, 1.0);
          const double pa = (pp + 1.0) * kPi / 4.0;
          cL = static_cast<float>(k * std::cos(pa));
          cR = static_cast<float>(k * std::sin(pa));
        }
        pitchOct = static_cast<double>(ip.env[InsParams::kPitch].amount) * envL[InsParams::kPitch] +
                   static_cast<double>(lfoV[InsParams::kPitch]);
        tx = std::clamp(ib.baseX + ip.env[InsParams::kModX].amount * envL[InsParams::kModX] + lfoV[InsParams::kModX], 0.f, 1.f);
        ty = std::clamp(ib.baseY + ip.env[InsParams::kModY].amount * envL[InsParams::kModY] + lfoV[InsParams::kModY], 0.f, 1.f);
      }
      float sl, sr;
      read(v.pos, sl, sr);
      const bool looping = loop && v.held;
      if (looping && !v.inLoop) v.inLoop = v.pos >= ls && v.pos < le;
      if (looping && v.inLoop && xfLen > 0.0) {
        const double d = v.dir > 0 ? le - v.pos : v.pos - ls;
        if (d >= 0.0 && d < xfLen) {
          const float w = static_cast<float>(1.0 - d / xfLen);
          float xl, xr;
          read(v.dir > 0 ? v.pos - ll : v.pos + ll, xl, xr);
          sl += (xl - sl) * w;
          sr += (xr - sr) * w;
        }
      }
      if (ib.filter) {
        if (!v.filterOn) {  // a fresh voice starts at its target; a running one from bypass
          v.filterOn = true;
          // Note: a filter type change while playing switches topology at
          // once, and an envelope enabled mid-note starts at its sustain.
          v.fx = v.played > 0 ? 1.f : tx;
          v.fy = v.played > 0 ? 0.f : ty;
          v.coefLeft = 0;
        }
        v.fx += (tx - v.fx) * smooth;
        v.fy += (ty - v.fy) * smooth;
        // Control rate: coefficients every 16 frames (Fast LP: 32), counted
        // per voice so the result does not depend on the block size.
        if (--v.coefLeft <= 0) {
          v.coefLeft = ftype == 0 ? 32 : 16;
          const double fc = std::clamp(20.0 * std::pow(1000.0, static_cast<double>(v.fx)), 10.0, 0.45 * sampleRate_);
          const double gg = std::tan(kPi * fc / sampleRate_);
          const bool svf = ftype >= 6;
          double q = 0.5 * std::pow(svf ? 48.0 : 24.0, static_cast<double>(v.fy));
          const bool twice = ftype == 5 || ftype == 7;
          if (twice) q = std::sqrt(q);
          const double kk = 1.0 / q;
          v.k = static_cast<float>(kk);
          v.a1 = static_cast<float>(1.0 / (1.0 + gg * (gg + kk)));
          v.a2 = static_cast<float>(gg) * v.a1;
          v.a3 = static_cast<float>(gg) * v.a2;
        }
        auto tpt = [&v](Voice::Stage& st, float x, float& bp) {
          const float v3 = x - st.ic2;
          const float v1 = v.a1 * st.ic1 + v.a2 * v3;
          const float v2 = st.ic2 + v.a2 * st.ic1 + v.a3 * v3;
          st.ic1 = 2.f * v1 - st.ic1;
          st.ic2 = 2.f * v2 - st.ic2;
          bp = v1;
          return v2;
        };
        float* io[2] = {&sl, &sr};
        for (int c = 0; c < 2; ++c) {
          const float x = *io[c];
          float bp = 0.f;
          const float lp = tpt(v.f1[c], x, bp);
          float y;
          switch (ftype) {
            case 2: y = v.k * bp; break;                 // BP (peak 1)
            case 3: y = x - v.k * bp - lp; break;        // HP
            case 4: y = x - v.k * bp; break;             // Notch
            case 5:
            case 7: y = tpt(v.f2[c], lp, bp); break;     // LP x2
            default: y = lp; break;                      // Fast LP, LP, SVF LP
          }
          *io[c] = y;
        }
      }
      if (v.xfade > 0) {
        const float w = static_cast<float>(v.xfade) / static_cast<float>(fadeFrames_ + 1);
        --v.xfade;
        oldL[f] += w * g * cL * sl;
        oldR[f] += w * g * cR * sr;
        g *= 1.f - w;
      }
      outL[f] += g * cL * sl;
      outR[f] += g * cR * sr;
      ++v.played;
      double r = rate;
      if (pitchOct != 0.0) r *= std::exp2(pitchOct);
      if (v.glideLeft > 0) {
        r *= v.glide;
        v.glide = --v.glideLeft > 0 ? v.glide * v.glideMul : 1.0;
      }
      if (v.bendLeft > 0) {
        r *= v.bend;
        v.bend *= v.bendMul;
        if (--v.bendLeft == 0) {  // lands exactly on the slide pitch
          v.rate = v.bendEnd;
          v.bend = 1.0;
          rate = v.rate * rateMul;
        }
      }
      v.pos += v.dir > 0 ? r : -r;
      if (looping && v.inLoop) {
        if (sp.pingPong) {
          const double hi = le - 1.0;  // last frame inside the loop
          for (int bounce = 0; bounce < 8 && (v.pos > hi || v.pos < ls); ++bounce) {
            if (v.pos > hi) {
              v.pos = 2.0 * hi - v.pos;
              v.dir = -1;
            } else {
              v.pos = 2.0 * ls - v.pos;
              v.dir = 1;
            }
          }
          v.pos = std::clamp(v.pos, ls, hi);
        } else if (v.dir > 0 && v.pos >= le) {
          v.pos = ls + std::fmod(v.pos - ls, ll);
        } else if (v.dir < 0 && v.pos < ls) {
          v.pos = le - std::fmod(le - v.pos, ll);
          if (v.pos >= le) v.pos = ls;
        }
      }
    }
    v.cutAt = -1;
    v.fresh = false;
    if (v.releasing && v.fadeLeft <= 0) v.on = false;
    if (orphan && v.on) needPrev = true;
  }
  nSlides_ = 0;
  // Global LFO phases run per channel while the transport plays (frame by
  // frame, like a voice, so the result does not depend on the block size).
  if (playing_)
    for (const Channel& c : snap.channels) {
      const InsParams& ip = c.sampler.ins;
      for (int t = 0; t < InsParams::kTargets; ++t) {
        const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
        if (!l.global || l.amount == 0.f) continue;
        ChanPhase* cp = chanPhase(c.id, false);
        if (!cp) break;
        const double inc = lfoHzOf(l, framesPerBeat_, sampleRate_) / sampleRate_;
        double& ph = cp->phase[static_cast<size_t>(t)];
        for (int i = 0; i < n; ++i) {
          ph += inc;
          wrap(ph);
        }
      }
    }
  return needPrev;
}

void Sampler::releaseAll() {
  for (Voice& v : voices_)
    if (v.on && !v.releasing) release(v, fadeFrames_);
}

bool Sampler::playing(int channel) const {
  return std::any_of(voices_.begin(), voices_.end(),
                     [&](const Voice& v) { return v.on && v.channelId == channel && v.gain > 0.f; });
}

int Sampler::activeVoices() const {
  int c = 0;
  for (const Voice& v : voices_) c += (v.on && !v.releasing) ? 1 : 0;
  return c;
}

int Sampler::releasingVoices() const {
  int c = 0;
  for (const Voice& v : voices_) c += (v.on && v.releasing) ? 1 : 0;
  return c;
}

}  // namespace musian
