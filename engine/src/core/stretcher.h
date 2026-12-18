#pragma once

#include <memory>

#include "core/audio_buffer.h"

namespace musian {

// Offline, pitch-preserving time-stretch (Signalsmith Stretch). `ratio` is
// output length / input length (original BPM / project BPM). Slow: call off
// the audio thread. Returns nullptr for an invalid ratio or empty input.
std::shared_ptr<const AudioBuffer> stretchBuffer(const AudioBuffer& src, double ratio, int sampleRate);

}  // namespace musian
