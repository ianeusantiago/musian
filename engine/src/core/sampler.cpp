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
  bool needPrev = false;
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
      v.pos = static_cast<int64_t>(static_cast<double>(v.pos) * static_cast<double>(avail) /
                                   static_cast<double>(v.bufFrames));
    v.buf = b;
    v.bufFrames = avail;

    // Mute/solo silence a voice but let it run on (FL behaviour), ramped.
    const bool audible = !ch->mute && !(anySolo && !ch->solo);
    const float target = audible ? 1.f : 0.f;
    if (v.mix < 0.f) v.mix = target;
    const float step = 1.f / static_cast<float>(fadeFrames_);
    double pan = std::isfinite(ch->pan) ? std::clamp(static_cast<double>(ch->pan), -1.0, 1.0) : 0.0;
    const double a = (pan + 1.0) * kPi / 4.0;
    const double k = static_cast<double>(ch->volume) * std::sqrt(2.0);
    const float gL = static_cast<float>(k * std::cos(a));
    const float gR = static_cast<float>(k * std::sin(a));

    int f = std::min(v.delay, n);
    v.delay -= f;
    for (; f < n && v.on; ++f) {
      if (v.pos >= avail) {
        v.on = false;
        break;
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
      outL[f] += g * gL * srcL[v.pos];
      outR[f] += g * gR * srcR[v.pos];
      ++v.pos;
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
