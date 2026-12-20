#include "core/sampler.h"

#include <algorithm>
#include <cmath>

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
                      const SamplerParams* params) {
  static const SamplerParams kDefaults{};
  const SamplerParams& p = params ? *params : kDefaults;
  offset = std::max(0, offset);
  // A voice that already sounds before `offset` (started in an earlier block,
  // or earlier in this one) is the one a cut/steal at `offset` reaches.
  auto before = [offset](const Voice& v) { return !v.fresh || v.delay < offset; };

  // Porta: the channel's latest voice (even fading) is where the glide starts.
  const Voice* latest = nullptr;
  for (const Voice& v : voices_)
    if (v.on && v.channelId == channelId && (!latest || v.age > latest->age)) latest = &v;
  const double prevRate = latest ? latest->rate * latest->glide : 0.0;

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
  const int mode = std::clamp(p.declick, 0, 5);
  nv.outFrames = mode == 1 ? fadeFrames_ : static_cast<int>(int64_t{kDeclickOutMs[mode]} * sampleRate_ / 1000);
  const int inMs = (mode == 2 && nv.startFrac <= 0.f) ? 0 : kDeclickInMs[mode];
  nv.attackLeft = nv.attackTotal = static_cast<int>(int64_t{inMs} * sampleRate_ / 1000);
  if (p.porta && p.slideMs > 0.f && prevRate > 0.0 && prevRate != nv.rate) {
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

void Sampler::stopAll() {
  for (Voice& v : voices_) v.on = false;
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
  for (const Channel& c : snap.channels) anySolo = anySolo || c.solo;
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
    const bool audible = !ch->mute && !(anySolo && !ch->solo);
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
    const double rate = v.rate * rateMul;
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
      if (v.cutAt >= 0 && f >= v.cutAt) {  // cut group / voice cap release
        v.cutAt = -1;
        if (!v.releasing) release(v, fadeFrames_);
      }
      if (v.noteLeft > 0 && --v.noteLeft == 0) {  // note-off
        v.held = false;
        if (!v.releasing) {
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
      if (v.xfade > 0) {
        const float w = static_cast<float>(v.xfade) / static_cast<float>(fadeFrames_ + 1);
        --v.xfade;
        oldL[f] += w * g * gL * sl;
        oldR[f] += w * g * gR * sr;
        g *= 1.f - w;
      }
      outL[f] += g * gL * sl;
      outR[f] += g * gR * sr;
      double r = rate;
      if (v.glideLeft > 0) {
        r *= v.glide;
        v.glide = --v.glideLeft > 0 ? v.glide * v.glideMul : 1.0;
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
  return needPrev;
}

void Sampler::releaseAll() {
  for (Voice& v : voices_)
    if (v.on && !v.releasing) release(v, fadeFrames_);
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
