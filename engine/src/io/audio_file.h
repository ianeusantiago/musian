#pragma once

#include <memory>
#include <string>

#include "core/audio_buffer.h"

namespace musian {

enum class LoadError { None, NotFound, Unsupported, Corrupt, TooLong };

struct LoadResult {
  std::shared_ptr<const AudioBuffer> buffer;
  LoadError error = LoadError::None;
  int sourceRate = 0;
};

// Decodes WAV/FLAC/MP3 (detected by extension AND magic bytes) and resamples
// to targetRate with r8brain CDSPResampler24 when needed. Output is always
// 2 channels: mono is duplicated (no attenuation); sources with more than two
// channels keep only the first two. Allocates; call off the audio thread.
LoadResult loadAudioFile(const std::string& path, int targetRate);

// Same formats, decoded at the file's own rate (sourceRate) keeping its
// channel count (1 or 2; more than two keep the first two). maxSeconds > 0:
// longer files fail with TooLong. Allocates; control thread.
LoadResult loadAudioFileNative(const std::string& path, double maxSeconds = 0);

}  // namespace musian
