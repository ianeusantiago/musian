#include "core/stretcher.h"

#include <algorithm>
#include <cmath>

#include "signalsmith-stretch/signalsmith-stretch.h"

namespace musian {

std::shared_ptr<const AudioBuffer> stretchBuffer(const AudioBuffer& src, double ratio, int sampleRate) {
  if (!(ratio > 0.0) || !std::isfinite(ratio) || src.channels < 1 || src.frames < 1 ||
      static_cast<int>(src.data.size()) < src.channels)
    return nullptr;
  const int64_t outFrames = std::max<int64_t>(1, std::llround(static_cast<double>(src.frames) * ratio));
  auto out = std::make_shared<AudioBuffer>();
  out->channels = src.channels;
  out->frames = outFrames;
  out->data.assign(static_cast<size_t>(src.channels), std::vector<float>(static_cast<size_t>(outFrames), 0.f));

  signalsmith::stretch::SignalsmithStretch<float> st;
  st.presetDefault(src.channels, static_cast<float>(sampleRate));
  if (!st.exact(src.data, static_cast<int>(src.frames), out->data, static_cast<int>(outFrames))) {
    // Too short for the spectral stretcher: linear resample (pitch shifts, but
    // such sounds are only a few ms long).
    for (int c = 0; c < src.channels; ++c) {
      const auto& in = src.data[static_cast<size_t>(c)];
      auto& o = out->data[static_cast<size_t>(c)];
      for (int64_t i = 0; i < outFrames; ++i) {
        const double p = static_cast<double>(i) / ratio;
        const int64_t a = std::min<int64_t>(static_cast<int64_t>(p), src.frames - 1);
        const int64_t b = std::min<int64_t>(a + 1, src.frames - 1);
        const float t = static_cast<float>(p - static_cast<double>(a));
        o[static_cast<size_t>(i)] = in[static_cast<size_t>(a)] * (1.f - t) + in[static_cast<size_t>(b)] * t;
      }
    }
  }
  return out;
}

}  // namespace musian
