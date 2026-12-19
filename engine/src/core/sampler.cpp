#include "core/sampler.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
}

Sampler::Sampler(int sampleRate) : fadeFrames_(std::max(1, sampleRate / 100)) {}

void Sampler::trigger(int channelId, int offset, double rate, float gain, int64_t lengthFrames) {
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
  if (active >= kMaxVoices && oldest) {
    oldest->releasing = true;
    oldest->fadeLeft = fadeFrames_;
  }
  if (!freeSlot) {
    // Every slot busy (stolen voices still fading): hard-cut the oldest fading one.
    for (Voice& v : voices_)
      if (v.releasing && (!freeSlot || v.age < freeSlot->age)) freeSlot = &v;
  }
  if (!freeSlot) return;
  *freeSlot = Voice{};
  freeSlot->on = true;
  freeSlot->channelId = channelId;
  freeSlot->delay = std::max(0, offset);
  freeSlot->age = ++counter_;
  freeSlot->rate = (std::isfinite(rate) && rate > 0.0) ? rate : 1.0;
  freeSlot->gain = std::isfinite(gain) ? std::max(0.f, gain) : 0.f;
  freeSlot->noteLeft = std::max<int64_t>(0, lengthFrames);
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
    if (orphan && !v.releasing) {
      v.releasing = true;
      v.fadeLeft = fadeFrames_;
    }
    const bool stereo = b->channels > 1 && b->data.size() > 1;
    const float* srcL = b->data[0].data();
    const float* srcR = stereo ? b->data[1].data() : srcL;
    int64_t avail = std::min<int64_t>(b->frames, static_cast<int64_t>(b->data[0].size()));
    if (stereo) avail = std::min<int64_t>(avail, static_cast<int64_t>(b->data[1].size()));
    if (v.buf && v.buf != b && v.bufFrames > 0)  // stretched buffer swapped in
      v.pos = v.pos * static_cast<double>(avail) / static_cast<double>(v.bufFrames);
    v.buf = b;
    v.bufFrames = avail;

    // Mute/solo silence a voice but let it run on (FL behaviour), ramped.
    const bool audible = !ch->mute && !(anySolo && !ch->solo);
    const float target = audible ? 1.f : 0.f;
    if (v.mix < 0.f) v.mix = target;
    const float step = 1.f / static_cast<float>(fadeFrames_);
    float volume = ch->volume, panIn = ch->pan;
    double rateMul = 1.0;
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
    for (; f < n && v.on; ++f) {
      if (!(v.pos < end)) {
        v.on = false;
        break;
      }
      if (v.noteLeft > 0 && --v.noteLeft == 0 && !v.releasing) {  // note-off
        v.releasing = true;
        v.fadeLeft = fadeFrames_;
      }
      if (v.mix < target) v.mix = std::min(target, v.mix + step);
      else if (v.mix > target) v.mix = std::max(target, v.mix - step);
      float g = v.mix;
      if (v.releasing) {
        if (v.fadeLeft <= 0) {
          v.on = false;
          break;
        }
        g *= static_cast<float>(v.fadeLeft) / static_cast<float>(fadeFrames_ + 1);
        --v.fadeLeft;
      }
      g *= v.gain;
      const int64_t i0 = static_cast<int64_t>(v.pos);
      const int64_t i1 = std::min(i0 + 1, avail - 1);
      const float fr = static_cast<float>(v.pos - static_cast<double>(i0));
      const float sl = srcL[i0] + (srcL[i1] - srcL[i0]) * fr;
      const float sr = srcR[i0] + (srcR[i1] - srcR[i0]) * fr;
      if (v.xfade > 0) {
        const float w = static_cast<float>(v.xfade) / static_cast<float>(fadeFrames_ + 1);
        --v.xfade;
        oldL[f] += w * g * gL * sl;
        oldR[f] += w * g * gR * sr;
        g *= 1.f - w;
      }
      outL[f] += g * gL * sl;
      outR[f] += g * gR * sr;
      v.pos += rate;
    }
    if (v.releasing && v.fadeLeft <= 0) v.on = false;
    if (orphan && v.on) needPrev = true;
  }
  return needPrev;
}

void Sampler::releaseAll() {
  for (Voice& v : voices_)
    if (v.on && !v.releasing) {
      v.releasing = true;
      v.fadeLeft = fadeFrames_;
    }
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
