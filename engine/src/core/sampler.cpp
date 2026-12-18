#include "core/sampler.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
}

Sampler::Sampler(int sampleRate) : fadeFrames_(std::max(1, sampleRate / 100)) {}

void Sampler::trigger(int channelId, int offset) {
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
}

void Sampler::stopAll() {
  for (Voice& v : voices_) v.on = false;
}

void Sampler::render(const PatternSnapshot& snap, float* outL, float* outR, int n) {
  bool anySolo = false;
  for (const Channel& c : snap.channels) anySolo = anySolo || c.solo;
  for (Voice& v : voices_) {
    if (!v.on) continue;
    const Channel* ch = nullptr;
    for (const Channel& c : snap.channels)
      if (c.id == v.channelId) {
        ch = &c;
        break;
      }
    const AudioBuffer* b = ch ? ch->buffer.get() : nullptr;
    if (!b || b->channels < 1 || b->data.empty()) {
      v.on = false;  // channel removed (or empty): stop at once
      continue;
    }
    const bool stereo = b->channels > 1 && b->data.size() > 1;
    const float* srcL = b->data[0].data();
    const float* srcR = stereo ? b->data[1].data() : srcL;
    int64_t avail = std::min<int64_t>(b->frames, static_cast<int64_t>(b->data[0].size()));
    if (stereo) avail = std::min<int64_t>(avail, static_cast<int64_t>(b->data[1].size()));

    // Mute/solo silence a voice but let it run on (FL behaviour).
    const bool audible = !ch->mute && !(anySolo && !ch->solo);
    double pan = std::isfinite(ch->pan) ? std::clamp(static_cast<double>(ch->pan), -1.0, 1.0) : 0.0;
    const double a = (pan + 1.0) * kPi / 4.0;
    const double k = audible ? static_cast<double>(ch->volume) * std::sqrt(2.0) : 0.0;
    const float gL = static_cast<float>(k * std::cos(a));
    const float gR = static_cast<float>(k * std::sin(a));

    int f = std::min(v.delay, n);
    v.delay -= f;
    for (; f < n && v.on; ++f) {
      if (v.pos >= avail) {
        v.on = false;
        break;
      }
      float g = 1.0f;
      if (v.releasing) {
        if (v.fadeLeft <= 0) {
          v.on = false;
          break;
        }
        g = static_cast<float>(v.fadeLeft) / static_cast<float>(fadeFrames_ + 1);
        --v.fadeLeft;
      }
      outL[f] += g * gL * srcL[v.pos];
      outR[f] += g * gR * srcR[v.pos];
      ++v.pos;
    }
    if (v.releasing && v.fadeLeft <= 0) v.on = false;
  }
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
