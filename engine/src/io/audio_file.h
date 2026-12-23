#pragma once

#include <filesystem>
#include <memory>
#include <string>

#include "core/audio_buffer.h"

namespace musian {

// Paths cross the API as UTF-8; the narrow fs::path constructor would read
// them in the system code page. Throws std::system_error on invalid UTF-8.
inline std::filesystem::path utf8Path(const std::string& s) {
  return std::filesystem::path(std::u8string(s.begin(), s.end()));
}

// `p` as the system calls take it at any length: on Windows a path near or
// past 260 characters gets the `\\?\` (or `\\?\UNC\`) form, made absolute first.
std::filesystem::path osPath(const std::filesystem::path& p);
// create_directories for any length.
bool makeFolders(const std::filesystem::path& p);

enum class LoadError { None, NotFound, Unsupported, Corrupt, TooLong };

enum class AudioKind { Wav, Flac, Mp3 };
// Format by extension, confirmed by the first bytes (MP3 has none to check).
LoadError probeAudioFile(const std::filesystem::path& path, AudioKind& kind);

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
