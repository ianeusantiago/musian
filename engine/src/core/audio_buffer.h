#pragma once

#include <cstdint>
#include <vector>

namespace musian {

// Non-interleaved float audio: data[channel][frame].
struct AudioBuffer {
  int channels = 0;
  int64_t frames = 0;
  std::vector<std::vector<float>> data;
};

}  // namespace musian
