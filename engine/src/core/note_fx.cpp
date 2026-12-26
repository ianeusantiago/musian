#include "core/note_fx.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr int kChords[9][4] = {{0, -1, -1, -1}, {0, 4, 7, -1}, {0, 3, 7, -1}, {0, 5, 7, -1}, {0, 4, 7, 10},
                               {0, 3, 7, 10},   {0, 4, 7, 11}, {0, 3, 6, -1}, {0, 4, 8, -1}};

uint64_t mix64(uint64_t x) {  // splitmix64 finaliser
  x += 0x9E3779B97F4A7C15ull;
  x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ull;
  x = (x ^ (x >> 27)) * 0x94D049BB133111EBull;
  return x ^ (x >> 31);
}
int64_t framesOf(double steps, double stepFrames) { return static_cast<int64_t>(std::floor(steps * stepFrames)); }
int64_t scaled(int64_t t, int64_t clock, double ratio) {
  return t > clock ? clock + std::llround(static_cast<double>(t - clock) * ratio) : t;
}
}  // namespace

void NoteFx::reset() {
  nRing_ = 0;
  ringNext_ = kNever;
  dropHeld();
  arpCount_ = 0;
}

void NoteFx::seek(int64_t clock) {
  int k = 0;
  for (int i = 0; i < nHeld_; ++i)
    if (held_[static_cast<size_t>(i)].props.live) held_[static_cast<size_t>(k++)] = held_[static_cast<size_t>(i)];
  reset();
  nHeld_ = k;
  arpOn_ = k > 0;
  arpAt(clock);
}

void NoteFx::endLive(uint32_t note, int64_t frames) {
  frames = std::max<int64_t>(1, frames);
  for (int i = 0; i < nRing_; ++i)
    if (FxNote& n = ring_[static_cast<size_t>(i)]; n.live && n.live >> kLiveEchoBits == note)
      n.len = std::min(n.len, frames);
  for (int i = 0; i < nHeld_; ++i)
    if (Held& h = held_[static_cast<size_t>(i)]; h.props.live && h.props.live >> kLiveEchoBits == note)
      h.off = std::min(h.off, h.on + frames);
}

void NoteFx::dropLive() {
  for (int i = 0; i < nRing_;)
    if (ring_[static_cast<size_t>(i)].live) ring_[static_cast<size_t>(i)] = ring_[static_cast<size_t>(--nRing_)];
    else ++i;
  findNext();
  int k = 0;
  for (int i = 0; i < nHeld_; ++i)
    if (!held_[static_cast<size_t>(i)].props.live) held_[static_cast<size_t>(k++)] = held_[static_cast<size_t>(i)];
  nHeld_ = k;
  if (nHeld_ == 0) arpOn_ = false;
}

void NoteFx::input(const ChannelMisc& m, FxNote n, double stepFrames, int64_t songPos) {
  // Time: shift delays the onset, gate caps the length.
  if (m.shift > 0.f) n.at += framesOf(m.shift, stepFrames);
  if (m.gate > 0.f) {
    const int64_t cap = std::max<int64_t>(1, framesOf(m.gate, stepFrames));
    n.len = n.len > 0 ? std::min(n.len, cap) : cap;
  }
  if (m.arpDir <= 0) {
    echo(m, n, stepFrames);
    return;
  }
  // Arpeggiator: the note joins the held set (steps are held for one step).
  if (nHeld_ >= kHeld) {
    dropped.fetch_add(1, std::memory_order_relaxed);
    return;
  }
  const int64_t len = n.len > 0 ? n.len : std::max<int64_t>(1, framesOf(1.0, stepFrames));
  held_[static_cast<size_t>(nHeld_++)] = Held{n.at, n.at + len, n.pitch, n.vel, songPos, n};
  if (!arpOn_) {
    arpOn_ = true;
    arpAt(n.at);
    arpCount_ = 0;
    seed_ = static_cast<uint64_t>(songPos);
  }
}

void NoteFx::runArp(const ChannelMisc& m, int64_t end, const StepClock& sc) {
  if (m.arpDir <= 0) {  // switched off: the held set is dropped
    dropHeld();
    return;
  }
  while (arpOn_ && arpFrame() < end) {
    const int64_t t = arpFrame();
    for (int i = 0; i < nHeld_;)  // released notes leave at this arp step
      if (held_[static_cast<size_t>(i)].off <= t) held_[static_cast<size_t>(i)] = held_[static_cast<size_t>(--nHeld_)];
      else ++i;
    if (nHeld_ == 0) {
      arpOn_ = false;
      break;
    }
    // Sorted, deduplicated pitches of the held notes (+ chord, + octaves).
    std::array<int, kHeld * 4 * 4> s{};
    int ns = 0;
    const Held* latest = nullptr;
    const Held* future = nullptr;
    const int chord = std::clamp(m.arpChord, 0, 8);
    const int range = std::clamp(m.arpRange, 1, 4);
    for (int i = 0; i < nHeld_; ++i) {
      const Held& h = held_[static_cast<size_t>(i)];
      if (h.on > t) {
        if (!future || h.on < future->on) future = &h;
        continue;
      }
      if (!latest || h.on >= latest->on) latest = &h;
      for (int c = 0; c < 4 && kChords[chord][c] >= 0; ++c)
        for (int r = 0; r < range; ++r) {
          const int p = h.pitch + kChords[chord][c] + 12 * r;
          if (p <= 127) s[static_cast<size_t>(ns++)] = p;
        }
    }
    if (!latest) {  // only notes that start later: the arp restarts at the first
      arpAt(future->on);
      arpCount_ = 0;
      seed_ = static_cast<uint64_t>(future->songPos);
      continue;
    }
    std::sort(s.begin(), s.begin() + ns);
    const int mCount = static_cast<int>(std::unique(s.begin(), s.begin() + ns) - s.begin());
    const uint64_t pos = arpCount_ / static_cast<uint64_t>(std::clamp(m.arpRepeat, 1, 8));
    const uint64_t um = static_cast<uint64_t>(mCount);
    const uint64_t cyc = mCount <= 2 ? um : 2 * um - 2;
    int idx = 0;
    switch (m.arpDir) {
      case 1: idx = static_cast<int>(pos % um); break;
      case 2: idx = mCount - 1 - static_cast<int>(pos % um); break;
      case 3: {
        const int q = static_cast<int>(pos % cyc);
        idx = q < mCount ? q : 2 * mCount - 2 - q;
        break;
      }
      case 4: {
        const int q = static_cast<int>(pos % cyc);
        idx = q < mCount ? mCount - 1 - q : q - mCount + 1;
        break;
      }
      default: idx = static_cast<int>(mix64(seed_ ^ mix64(pos)) % um); break;
    }
    const double stepFrames = sc.at(t);
    const double speed = std::max(1.0, static_cast<double>(m.arpSpeed) * stepFrames);
    FxNote n = latest->props;  // the latest held note's properties
    n.step = false;
    n.live = 0;  // arp notes know their length
    n.at = t;
    n.pitch = s[static_cast<size_t>(idx)];
    n.vel = latest->vel;
    n.len = std::max<int64_t>(1, static_cast<int64_t>(std::floor(static_cast<double>(m.arpGate) * speed)));
    echo(m, n, stepFrames);
    ++arpCount_;
    arpRel_ = sc.advance(arpBase_, arpRel_, static_cast<double>(m.arpSpeed), speed);
  }
}

void NoteFx::echo(const ChannelMisc& m, const FxNote& n, double stepFrames) {
  push(n);
  const int count = std::clamp(m.echoCount, 0, 10);
  for (int k = 1; k <= count; ++k) {
    FxNote e = n;
    if (n.live) e.live = n.live + static_cast<uint32_t>(k);
    e.at = n.at + framesOf(static_cast<double>(m.echoTime) * k, stepFrames);  // time 0 = fat mode
    e.vel = n.vel * std::pow(m.echoFeedback, static_cast<float>(k));
    e.pitch = std::clamp(n.pitch + m.echoPitch * k, 0, 127);
    const float frac = static_cast<float>(k) / static_cast<float>(count);
    e.pan = n.pan + (m.echoPingPong ? (k % 2 ? m.echoPan : -m.echoPan) : m.echoPan * frac);
    e.modX = n.modX + m.echoModX * frac;
    push(e);
  }
}

void NoteFx::push(const FxNote& n) {
  if (nRing_ >= kRing) {  // full: the newest is dropped
    dropped.fetch_add(1, std::memory_order_relaxed);
    return;
  }
  FxNote& r = ring_[static_cast<size_t>(nRing_++)];
  r = n;
  r.seq = seq_++;
  ringNext_ = std::min(ringNext_, n.at);
}

void NoteFx::findNext() {
  ringNext_ = kNever;
  for (int i = 0; i < nRing_; ++i) ringNext_ = std::min(ringNext_, ring_[static_cast<size_t>(i)].at);
}

bool NoteFx::audiblePending() const {
  return std::any_of(ring_.begin(), ring_.begin() + nRing_, [](const FxNote& n) { return n.vel > kSilentVel; });
}

int NoteFx::collect(int64_t end, FxNote* due_) {
  if (ringNext_ >= end) return 0;
  int due = 0;
  for (int i = 0; i < nRing_;) {
    if (ring_[static_cast<size_t>(i)].at < end) {
      due_[due++] = ring_[static_cast<size_t>(i)];
      ring_[static_cast<size_t>(i)] = ring_[static_cast<size_t>(--nRing_)];
    } else {
      ++i;
    }
  }
  findNext();
  // Insertion sort by (at, seq): few due events per block.
  for (int i = 1; i < due; ++i) {
    const FxNote x = due_[(i)];
    int j = i - 1;
    for (; j >= 0; --j) {
      const FxNote& y = due_[(j)];
      if (y.at < x.at || (y.at == x.at && y.seq < x.seq)) break;
      due_[(j + 1)] = y;
    }
    due_[(j + 1)] = x;
  }
  return due;
}

void NoteFx::rescale(int64_t clock, double ratio) {
  for (int i = 0; i < nRing_; ++i) {
    FxNote& n = ring_[static_cast<size_t>(i)];
    n.at = scaled(n.at, clock, ratio);
    if (n.len > 0) n.len = std::max<int64_t>(1, std::llround(static_cast<double>(n.len) * ratio));
  }
  findNext();
  for (int i = 0; i < nHeld_; ++i) {
    Held& h = held_[static_cast<size_t>(i)];
    h.on = scaled(h.on, clock, ratio);
    h.off = scaled(h.off, clock, ratio);
  }
  const double left = static_cast<double>(arpBase_ - clock) + arpRel_;  // to the next arp step
  if (arpOn_ && left > 0.0) {
    arpBase_ = clock;
    arpRel_ = left * ratio;
  }
}

}  // namespace musian
