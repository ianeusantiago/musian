#include "core/live_notes.h"

#include <algorithm>
#include <cmath>

namespace musian {

// ---------------------------------------------------------------- SongTrace

bool SongTrace::goesOn(const Piece& p) const {
  if (!count_) return false;
  const Piece& last = piece(0);
  const bool moving = p.state != LiveStamp::kStopped;
  return last.state == p.state && last.clock + last.length == p.clock &&
         p.frame == last.frame + (moving ? last.length : 0);
}

bool SongTrace::extend(const Piece& p) {
  if (!goesOn(p)) return false;
  Piece& last = pieces_[static_cast<size_t>((next_ - 1 + kPieces) % kPieces)];
  if (last.mapped != p.mapped || last.pattern != p.pattern || (!p.mapped && last.fpb != p.fpb)) return false;
  last.length += p.length;
  return true;
}

bool SongTrace::add(Piece& p) {
  const bool on = goesOn(p), same = on && piece(0).pattern == p.pattern;
  if (p.state == LiveStamp::kPlaying && !on) ++pass_;
  p.pass = p.state == LiveStamp::kLeadIn ? pass_ + 1 : pass_;
  pieces_[static_cast<size_t>(next_)] = p;
  next_ = (next_ + 1) % kPieces;
  count_ = std::min(count_ + 1, kPieces);
  return !same;
}

SongTrace::Place SongTrace::at(int64_t clock) const {
  Place out;
  if (!count_) return out;
  int back = 0;
  while (back + 1 < count_ && piece(back).clock > clock) ++back;
  const Piece& p = piece(back);
  int64_t d = std::clamp<int64_t>(clock - p.clock, 0, p.length);
  const Piece* from = &p;
  out.state = p.state;
  if (p.state == LiveStamp::kStopped) {
    if (back > 0 && piece(back - 1).state != LiveStamp::kStopped) {  // just before Play: counted back from it
      from = &piece(back - 1);
      d = clock - from->clock;
      out.state = LiveStamp::kLeadIn;
    } else {
      d = 0;
    }
  }
  out.frame = from->frame + d;
  out.tick = from->tick + static_cast<double>(d) * TempoMap::kPpq / from->fpb;
  out.mapped = from->mapped && out.state != LiveStamp::kLeadIn;
  out.pass = from->pass;
  out.pattern = from->pattern;
  return out;
}

// ---------------------------------------------------------------- producers

bool LiveNotes::ends(const LiveEvent& e) {
  if (e.kind != LiveEvent::kMidi) return e.kind != LiveEvent::kOn;
  switch (e.status & 0xF0) {
    case 0x80: return true;
    case 0x90: return e.d2 == 0;
    case 0xB0: return e.d1 == 64 || e.d1 == 120 || e.d1 == 121 || e.d1 == 123;
    case 0xE0: return true;
    default: return false;
  }
}

bool LiveNotes::audible(const LiveEvent& e) {
  return ends(e) || e.kind == LiveEvent::kOn || (e.status & 0xF0) == 0x90;
}

bool LiveNotes::send(int slot, const LiveEvent& e) {
  Slot& s = slots_[static_cast<size_t>(slot)];
  if (s.q.push(e)) return true;
  dropped_.fetch_add(1, std::memory_order_relaxed);
  if (e.kind == LiveEvent::kPanic) {
    for (Slot& o : slots_) o.lost.store(true, std::memory_order_release);
  } else if (ends(e)) {
    s.lost.store(true, std::memory_order_release);
  }
  return false;
}

void LiveNotes::configure(int slot, int curve, float bendSemis) {
  Slot& s = slots_[static_cast<size_t>(slot)];
  s.curve.store(curve, std::memory_order_relaxed);
  s.bendRange.store(bendSemis, std::memory_order_relaxed);
}

// ---------------------------------------------------------------- time

void LiveNotes::beginCallback(int n, int64_t nowNs) {
  // The callbacks' own jitter (at most a few ms) is averaged out; a real jump
  // (device stalled, resumed) is followed at once.
  const double off = static_cast<double>(nowNs) * 1e-9 - static_cast<double>(clock_) / sampleRate_;
  if (!anchored_ || std::fabs(off - anchor_) > 0.02) {
    anchor_ = off;
    if (!anchored_) buffer_ = n;
    anchored_ = true;
  } else {
    anchor_ += 0.1 * (off - anchor_);
  }
  timed_ = true;
  latencyNow_ = latency_.load(std::memory_order_acquire);
  blockEnd_ = clock_ + n + buffer_;  // nothing waits longer, whatever the clocks say
  buffer_ = n;
}

void LiveNotes::beginUntimed() {
  timed_ = anchored_ = false;
  latencyNow_ = 0;
}

bool LiveNotes::queue(int slot, const LiveEvent& e, int64_t at, int64_t clock) {
  if (tail_ == kPending) {
    if (head_ == 0) return false;
    std::copy(pending_.get() + head_, pending_.get() + tail_, pending_.get());
    tail_ -= head_;
    head_ = 0;
  }
  int i = tail_++;
  for (; i > head_ && pending_[static_cast<size_t>(i - 1)].at > at; --i)
    pending_[static_cast<size_t>(i)] = pending_[static_cast<size_t>(i - 1)];
  pending_[static_cast<size_t>(i)] = {e, slot, target_.load(std::memory_order_acquire), at, clock};
  return true;
}

void LiveNotes::take(Host& h) {
  if (discard_.exchange(false, std::memory_order_acq_rel)) discardAll(h);
  for (int i = 0; i < kSlots; ++i) {
    Slot& s = slots_[static_cast<size_t>(i)];
    const bool lost = s.lost.exchange(false, std::memory_order_acq_rel);  // read first: what it cut off is taken below
    bool room = true;
    for (int k = 0; k < 1024; ++k) {
      if (tail_ - head_ >= kPending - 1) {  // one place is left for the reset
        room = false;
        break;
      }
      LiveEvent e;
      if (!s.q.pop(e)) break;
      int64_t clock = clock_, at = clock_;
      if (timed_) {
        clock = std::max<int64_t>(
            0, std::llround((static_cast<double>(e.timeNs) * 1e-9 - anchor_) * sampleRate_));
        clock = std::min(clock, blockEnd_);
        at = std::clamp(clock + buffer_, clock_, blockEnd_);
      }
      // A fast wheel must not cut the block at every message.
      if (e.kind == LiveEvent::kMidi && (e.status & 0xF0) == 0xE0) at = (at + 31) / 32 * 32;
      s.lastAt = at = std::max(at, s.lastAt);
      s.lastClock = clock = std::max(clock, s.lastClock);
      queue(i, e, at, clock);
    }
    if (!lost) continue;
    LiveEvent gone;
    gone.kind = LiveEvent::kGone;
    s.lastAt = std::max(s.lastAt, clock_);
    if (!room || !queue(i, gone, s.lastAt, std::max(s.lastClock, playedNow())))
      s.lost.store(true, std::memory_order_release);  // next block
  }
}

// ---------------------------------------------------------------- notes

bool LiveNotes::startsBefore(int64_t clock) const {
  for (int i = head_; i < tail_; ++i) {
    const Pending& p = pending_[static_cast<size_t>(i)];
    if (p.at >= clock) return false;  // by time
    if (p.e.kind == LiveEvent::kOn || (p.e.kind == LiveEvent::kMidi && (p.e.status & 0xF0) == 0x90 && p.e.d2 > 0))
      return true;
  }
  return false;
}

int64_t LiveNotes::nextDue(Host& h) {
  while (head_ < tail_ && !audible(pending_[static_cast<size_t>(head_)].e)) {
    apply(pending_[static_cast<size_t>(head_)], h);
    ++head_;
  }
  if (head_ == tail_) head_ = tail_ = 0;
  int64_t due = head_ < tail_ ? pending_[static_cast<size_t>(head_)].at : kNever;
  for (int i = 0; i < nOffs_; ++i) due = std::min(due, offs_[static_cast<size_t>(i)].at);
  return due;
}

void LiveNotes::run(int64_t clock, Host& h) {
  now_ = clock;
  for (int i = 0; i < nOffs_;) {
    const Off o = offs_[static_cast<size_t>(i)];
    if (o.at > clock) {
      ++i;
      continue;
    }
    offs_[static_cast<size_t>(i)] = offs_[static_cast<size_t>(--nOffs_)];
    h.liveStop(o.channel, o.tag);
  }
  while (head_ < tail_ && pending_[static_cast<size_t>(head_)].at <= clock) {
    const Pending p = pending_[static_cast<size_t>(head_++)];
    apply(p, h);
  }
}

void LiveNotes::advance(int n) {
  clock_ += n;
  if (outLost_) {  // the app reads again: tell it
    LiveStamp s;
    s.type = LiveStamp::kLost;
    s.clock = lastStamp_;
    if (out_.push(s)) outLost_ = false;
  }
}

void LiveNotes::apply(const Pending& p, Host& h) {
  now_ = std::max(now_, clock_);
  switch (p.e.kind) {
    case LiveEvent::kMidi: midi(p, h); break;
    case LiveEvent::kOn: noteOn(p, 0, p.e.pitch, p.e.vel, p.e.channel, h); break;
    case LiveEvent::kOff: noteOff(p, 0, p.e.pitch, p.e.channel, h); break;
    case LiveEvent::kGone: resetSlot(p.slot, p.clock, h); break;
    case LiveEvent::kPanic:
      while (nHeld_ > 0) end(nHeld_ - 1, p.clock, true, true, h);
      for (int i = 0; i < nOffs_; ++i) h.liveStop(offs_[static_cast<size_t>(i)].channel, offs_[static_cast<size_t>(i)].tag);
      nOffs_ = 0;
      h.liveSilence();
      for (int i = 0; i < kSlots; ++i) resetSlot(i, p.clock, h);
      break;
  }
}

void LiveNotes::midi(const Pending& p, Host& h) {
  Slot& s = slots_[static_cast<size_t>(p.slot)];
  const int mch = p.e.status & 0x0F, d1 = p.e.d1, d2 = p.e.d2;
  LiveStamp out;
  out.device = p.e.handle;
  out.midiChannel = mch;
  out.channel = p.target;
  out.value = static_cast<float>(d2) / 127.f;
  switch (p.e.status & 0xF0) {
    case 0x90:
      if (d2 > 0) {
        const int curve = s.curve.load(std::memory_order_relaxed);
        const float v = out.value;
        noteOn(p, mch, d1, curve == 0 ? std::pow(v, 0.6f) : curve == 2 ? std::pow(v, 1.7f) : v, p.target, h);
        return;
      }
      [[fallthrough]];
    case 0x80: noteOff(p, mch, d1, 0, h); return;
    case 0xB0: {
      out.type = LiveStamp::kController;
      out.data = d1;
      emit(out, p.clock, h);
      const uint16_t bit = static_cast<uint16_t>(1u << mch);
      if (d1 == 64 && d2 >= 64) {
        s.pedal = static_cast<uint16_t>(s.pedal | bit);
      } else if (d1 == 64 || d1 == 121) {  // pedal up / reset controllers
        s.pedal = static_cast<uint16_t>(s.pedal & ~bit);
        endSlot(p.slot, mch, true, p.clock, false, h);
        if (d1 == 121) setWheel(p.slot, 0.f);
      } else if (d1 == 120 || d1 == 123) {  // all sound / notes off
        endSlot(p.slot, mch, false, p.clock, false, h);
      }
      return;
    }
    case 0xE0: {
      const int v = (d2 << 7 | d1) - 8192;
      out.type = LiveStamp::kPitchBend;
      out.value = v < 0 ? static_cast<float>(v) / 8192.f : static_cast<float>(v) / 8191.f;
      setWheel(p.slot, out.value * s.bendRange.load(std::memory_order_relaxed));
      emit(out, p.clock, h);
      return;
    }
    case 0xD0:
      out.type = LiveStamp::kPressure;
      out.value = static_cast<float>(d1) / 127.f;
      emit(out, p.clock, h);
      return;
    default: return;  // key pressure, programs: not used
  }
}

int LiveNotes::find(int slot, int midiChannel, int pitch, int channel) const {
  for (int i = 0; i < nHeld_; ++i) {
    const Held& n = held_[static_cast<size_t>(i)];
    if (n.slot == slot && n.pitch == pitch && (slot == 0 ? n.channel == channel : n.midiChannel == midiChannel)) return i;
  }
  return -1;
}

void LiveNotes::noteOn(const Pending& p, int midiChannel, int pitch, float vel, int channel, Host& h) {
  if (const int i = find(p.slot, midiChannel, pitch, channel); i >= 0)  // hit again (under the pedal)
    end(i, p.clock, false, false, h);
  if (nHeld_ == kHeld) end(0, p.clock, true, false, h);
  Held n;
  n.slot = p.slot;
  n.handle = p.e.handle;
  n.midiChannel = midiChannel;
  n.pitch = pitch;
  n.channel = channel;
  if (++lastNote_ >= 1u << (31 - kLiveEchoBits)) lastNote_ = 1;
  n.note = lastNote_;
  n.at = now_;
  const bool plays = h.liveChannel(channel);
  if (!plays) n.channel = p.slot == 0 ? channel : 0;  // no target: stamped, not heard
  held_[static_cast<size_t>(nHeld_++)] = n;
  LiveStamp out;
  out.type = LiveStamp::kNoteOn;
  out.device = n.handle;
  out.midiChannel = midiChannel;
  out.data = pitch;
  out.value = vel;
  out.channel = n.channel;
  out.note = static_cast<int>(n.note);
  emit(out, p.clock, h);
  if (!plays) return;
  h.liveStart(channel, pitch, vel, n.note << kLiveEchoBits);
  if (slots_[static_cast<size_t>(p.slot)].wheel != 0.f)
    for (int i = 0; i < nRoutes_; ++i)
      if (routes_[static_cast<size_t>(i)].note == n.note) bendChannel(p.slot, routes_[static_cast<size_t>(i)].channel);
}

void LiveNotes::noteOff(const Pending& p, int midiChannel, int pitch, int channel, Host& h) {
  const int i = find(p.slot, midiChannel, pitch, channel);
  if (i < 0) return;  // ended already (stop, panic, export...)
  if (p.slot > 0 && (slots_[static_cast<size_t>(p.slot)].pedal >> midiChannel & 1)) {
    held_[static_cast<size_t>(i)].keyUp = true;
    return;
  }
  end(i, p.clock, false, false, h);
}

bool LiveNotes::addRoute(int channel, uint32_t tag, double stepFrames, float shift, float echoTime, int echoes) {
  if (nRoutes_ == kRoutes) {
    dropped_.fetch_add(1, std::memory_order_relaxed);
    return false;
  }
  routes_[static_cast<size_t>(nRoutes_++)] = {tag >> kLiveEchoBits, channel, std::clamp(echoes, 0, 10),
                                              stepFrames, shift, echoTime};
  return true;
}

void LiveNotes::end(int i, int64_t clock, bool forced, bool hard, Host& h) {
  const Held n = held_[static_cast<size_t>(i)];
  std::copy(held_.begin() + i + 1, held_.begin() + nHeld_, held_.begin() + i);  // stays in the order played
  --nHeld_;
  int keep = 0;
  for (int r = 0; r < nRoutes_; ++r) {
    const Route t = routes_[static_cast<size_t>(r)];
    if (t.note != n.note) {
      routes_[static_cast<size_t>(keep++)] = t;
      continue;
    }
    h.liveNoteEnded(t.channel, t.note, now_ - n.at + 1);
    for (int k = 0; k <= t.echoes; ++k) {
      // As NoteFx delays the onsets (Time shift, echo k).
      const int64_t d = static_cast<int64_t>(std::floor(t.shift * t.stepFrames)) +
                        static_cast<int64_t>(std::floor(static_cast<double>(t.echoTime) * k * t.stepFrames));
      const uint32_t tag = (t.note << kLiveEchoBits) + static_cast<uint32_t>(k);
      if (hard || d <= 0 || nOffs_ == kOffs) h.liveStop(t.channel, tag);
      else offs_[static_cast<size_t>(nOffs_++)] = {now_ + d, t.channel, tag};
    }
  }
  nRoutes_ = keep;
  LiveStamp out;
  out.type = LiveStamp::kNoteOff;
  out.device = n.handle;
  out.midiChannel = n.midiChannel;
  out.data = n.pitch;
  out.channel = n.channel;
  out.note = static_cast<int>(n.note);
  out.forced = forced;
  emit(out, clock, h);
}

void LiveNotes::endSlot(int slot, int midiChannel, bool pedalOnly, int64_t clock, bool forced, Host& h) {
  for (int i = 0; i < nHeld_;) {
    const Held& n = held_[static_cast<size_t>(i)];
    if (n.slot == slot && (midiChannel < 0 || n.midiChannel == midiChannel) && (!pedalOnly || n.keyUp))
      end(i, clock, forced, false, h);
    else
      ++i;
  }
}

void LiveNotes::resetSlot(int slot, int64_t clock, Host& h) {
  endSlot(slot, -1, false, clock, true, h);
  slots_[static_cast<size_t>(slot)].pedal = 0;
  setWheel(slot, 0.f);
}

void LiveNotes::sweep(Host& h) {
  now_ = clock_;
  for (int i = 0; i < nHeld_;) {
    const Held& n = held_[static_cast<size_t>(i)];
    if (n.channel != 0 && !h.liveChannel(n.channel)) end(i, playedNow(), true, true, h);
    else ++i;
  }
}

void LiveNotes::dropAll(Host& h) {
  now_ = clock_;
  while (nHeld_ > 0) end(nHeld_ - 1, playedNow(), true, true, h);
  for (int i = 0; i < nOffs_; ++i) h.liveStop(offs_[static_cast<size_t>(i)].channel, offs_[static_cast<size_t>(i)].tag);
  nOffs_ = 0;
  h.liveSilence();
}

void LiveNotes::discardAll(Host& h) {
  dropAll(h);
  discardInput();
  head_ = tail_ = 0;
  for (Slot& s : slots_) {
    s.pedal = 0;
    s.wheel = 0.f;
  }
  nWheels_ = nBends_ = 0;
  anchored_ = false;
}

void LiveNotes::discardInput() {
  LiveEvent e;
  for (Slot& s : slots_) {
    s.lost.store(false, std::memory_order_release);
    for (int k = 0; k < 1024 && s.q.pop(e); ++k) {
    }
  }
}

// ---------------------------------------------------------------- wheel

void LiveNotes::setWheel(int slot, float semis) {
  slots_[static_cast<size_t>(slot)].wheel = semis;
  int keep = 0;
  for (int i = 0; i < nWheels_; ++i) {
    Wheel w = wheels_[static_cast<size_t>(i)];
    if (w.slot == slot) w.semis = semis;
    if (w.semis != 0.f) wheels_[static_cast<size_t>(keep++)] = w;
  }
  nWheels_ = keep;
  if (semis != 0.f)
    for (int i = 0; i < nHeld_; ++i) {
      if (held_[static_cast<size_t>(i)].slot != slot) continue;
      for (int r = 0; r < nRoutes_; ++r)
        if (routes_[static_cast<size_t>(r)].note == held_[static_cast<size_t>(i)].note)
          bendChannel(slot, routes_[static_cast<size_t>(r)].channel);
    }
  sumWheels();
}

void LiveNotes::bendChannel(int slot, int channel) {
  for (int i = 0; i < nWheels_; ++i)
    if (wheels_[static_cast<size_t>(i)].slot == slot && wheels_[static_cast<size_t>(i)].channel == channel) return;
  if (nWheels_ == kWheels) return;
  wheels_[static_cast<size_t>(nWheels_++)] = {slot, channel, slots_[static_cast<size_t>(slot)].wheel};
  sumWheels();
}

void LiveNotes::sumWheels() {
  nBends_ = 0;
  for (int i = 0; i < nWheels_; ++i) {
    const Wheel& w = wheels_[static_cast<size_t>(i)];
    int b = 0;
    while (b < nBends_ && bends_[static_cast<size_t>(b)].channel != w.channel) ++b;
    if (b == nBends_) {
      bends_[static_cast<size_t>(b)].channel = w.channel;
      bendSemis_[static_cast<size_t>(b)] = 0.0;
      ++nBends_;
    }
    bendSemis_[static_cast<size_t>(b)] += static_cast<double>(w.semis);
  }
  for (int b = 0; b < nBends_; ++b) bends_[static_cast<size_t>(b)].rate = std::exp2(bendSemis_[static_cast<size_t>(b)] / 12.0);
}

double LiveNotes::bendSemis(int channel) const {
  for (int b = 0; b < nBends_; ++b)
    if (bends_[static_cast<size_t>(b)].channel == channel) return bendSemis_[static_cast<size_t>(b)];
  return 0.0;
}

// ---------------------------------------------------------------- stamps

void LiveNotes::emit(LiveStamp s, int64_t clock, Host& h) {
  clock = lastStamp_ = std::max(clock, lastStamp_);
  const SongTrace::Place p = trace_.at(clock - latencyNow_);
  s.clock = clock;
  s.frame = p.frame;
  s.tick = p.mapped ? h.liveTick(p.frame) : p.tick;
  s.state = p.state;
  s.pass = p.pass;
  s.pattern = p.pattern;
  push(s);
}

void LiveNotes::trace(SongTrace::Piece p, bool marks, Host& h) {
  if (p.length <= 0 || trace_.extend(p)) return;
  if (p.mapped) {
    p.fpb = h.liveFpb(p.frame);
    p.tick = h.liveTick(p.frame);
  }
  if (!trace_.add(p) || !marks) return;
  LiveStamp s;
  s.type = LiveStamp::kTransport;
  s.clock = p.clock;
  s.frame = p.frame;
  s.tick = p.tick;
  s.state = p.state;
  s.pass = p.pass;
  s.pattern = p.pattern;
  push(s);
}

void LiveNotes::push(const LiveStamp& s) {
  if (outLost_) {
    LiveStamp lost;
    lost.type = LiveStamp::kLost;
    lost.clock = s.clock;
    if (out_.push(lost)) outLost_ = false;
  }
  if (outLost_ || !out_.push(s)) {
    outLost_ = true;
    dropped_.fetch_add(1, std::memory_order_relaxed);
  }
}

}  // namespace musian
