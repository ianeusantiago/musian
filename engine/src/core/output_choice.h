#pragma once

// Which output to try next: the rules alone, without devices (engine_output.cpp
// opens what this picks).

#include <algorithm>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <tuple>
#include <vector>

#include "platform/audio_device.h"

namespace musian {

// Trouble with one output as it was opened. Forgotten when the outputs change
// (one comes, goes or gets another format, or the default moves), when it plays
// for a while and when the user's choice works.
struct OutputTrouble {
  int deaths = 0;        // streams that ended early
  bool stalled = false;  // one of them never played at all
  int refusals = 0;      // tries to go back to it from a substitute
  int wait = 0;          // polls to wait while something else plays
  int age = 0;           // polls since the last death or refusal
};

struct OutputKey {
  std::string endpoint;
  OutputMode mode = OutputMode::Shared;
  int bufferFrames = 0;
  bool operator<(const OutputKey& o) const {
    return std::tie(endpoint, mode, bufferFrames) < std::tie(o.endpoint, o.mode, o.bufferFrames);
  }
  bool operator==(const OutputKey&) const = default;
};

struct OutputStep {
  OutputConfig config;
  OutputKey key;
  bool operator==(const OutputStep&) const = default;
};

struct OutputScene {
  OutputConfig wish;
  OutputsNow now;
  std::map<OutputKey, OutputTrouble> trouble;
  std::optional<OutputKey> playing;
  std::optional<OutputKey> revive;  // it played and just died for the first time: again at once
  std::set<std::string> fresh;      // endpoints plugged or changed since the last look
  std::set<OutputKey> tried;        // at this poll
};

constexpr int kOutputMaxWait = 60;    // polls, while something else plays
constexpr int kOutputSilentWait = 2;  // polls, while nothing does

// 0 (n = 0), 1, 2, 4 .. kOutputMaxWait
inline int outputWait(int n) { return n <= 0 ? 0 : std::min(1 << std::min(n - 1, 6), kOutputMaxWait); }

// Best first: the choice, the same device in shared mode, the Windows default.
inline std::vector<OutputStep> outputLadder(const OutputConfig& wish, const std::string& def) {
  const std::string own = wish.id.empty() ? def : wish.id;
  std::vector<OutputStep> steps;
  auto add = [&](const OutputConfig& c, const std::string& endpoint) {
    const OutputKey k{endpoint, c.mode, c.bufferFrames};
    for (const OutputStep& s : steps)
      if (s.key == k) return;
    steps.push_back({c, k});
  };
  add(wish, own);
  add({wish.id, OutputMode::Shared, 0}, own);
  add({}, def);
  return steps;
}

inline bool outputPresent(const OutputsNow& now, const std::string& endpoint) {
  return now.formats.empty() || now.formats.count(endpoint);  // empty: the device does not tell
}

// What to open next, or nothing: then what plays goes on, or it stays silent
// until the next poll.
inline std::optional<OutputStep> nextOutput(const OutputScene& s) {
  const std::vector<OutputStep> ladder = outputLadder(s.wish, s.now.def);
  auto troubleOf = [&](const OutputKey& k) {
    const auto it = s.trouble.find(k);
    return it == s.trouble.end() ? OutputTrouble{} : it->second;
  };
  auto open = [&](const OutputStep& c) { return !s.tried.count(c.key) && outputPresent(s.now, c.key.endpoint); };

  if (s.playing) {
    for (const OutputStep& c : ladder) {
      if (c.key == *s.playing) return std::nullopt;  // nothing better
      if (!open(c)) continue;
      if (!s.now.formats.count(c.key.endpoint)) continue;  // only known outputs are worth leaving a healthy one
      // The same device cannot be tried without cutting the sound: only when it changed.
      if (c.key.endpoint == s.playing->endpoint && !s.fresh.count(c.key.endpoint)) continue;
      const OutputTrouble t = troubleOf(c.key);
      // One that does not play is not worth a silent moment, but for the Windows
      // default: what plays is then neither it nor the choice.
      if ((t.stalled || t.deaths > 1) && !(c.key == OutputKey{s.now.def, OutputMode::Shared, 0})) continue;
      if (t.age < t.wait) continue;
      return c;
    }
    return std::nullopt;
  }

  std::vector<OutputStep> all = ladder;
  for (const auto& [id, format] : s.now.formats) {
    const OutputKey k{id, OutputMode::Shared, 0};
    if (std::none_of(all.begin(), all.end(), [&](const OutputStep& a) { return a.key == k; }))
      all.push_back({{id, OutputMode::Shared, 0}, k});
  }
  for (const OutputStep& c : all)
    if (open(c) && (troubleOf(c.key).deaths == 0 || c.key == s.revive)) return c;
  // All that is there died before: the one left alone the longest.
  std::optional<OutputStep> best;
  int oldest = -1;
  for (const OutputStep& c : all) {
    const OutputTrouble t = troubleOf(c.key);
    if (!open(c) || t.age < std::min(t.wait, kOutputSilentWait) || t.age <= oldest) continue;
    oldest = t.age;
    best = c;
  }
  return best;
}

}  // namespace musian
