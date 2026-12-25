#include "instruments/drum_pads.h"

#include <algorithm>

#include "synth/oscillator.h"

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr float kSilent = 1e-5f;  // -100 dB
// The six squares of the metallic pieces (Hz); the cowbell uses the last two.
constexpr double kMetalHz[6] = {205.3, 304.4, 369.6, 522.7, 540.0, 800.0};

uint32_t scramble(uint32_t x) {
  x += 0x9E3779B9u;
  x = (x ^ (x >> 16)) * 0x85EBCA6Bu;
  x = (x ^ (x >> 13)) * 0xC2B2AE35u;
  return x ^ (x >> 16);
}
double semitones(double s) { return s != 0.0 ? std::exp2(s / 12.0) : 1.0; }
}  // namespace

DrumPads::DrumPads(int sampleRate)
    : InstrumentBase(sampleRate, drumpads::kDefaults),
      current_(new Kit),
      chokeFrames_(std::max(1, sr_ / 200)),
      noiseGain_(std::sqrt(sr_ / 48000.0)),
      dcA_(static_cast<float>(1.0 - std::exp(-2.0 * kPi * 10.0 / sr_))) {
  (void)synth::sineTable();  // built here, not on the audio thread
  for (auto& i : insert_) i.store(-1, std::memory_order_relaxed);
  padInsert_.fill(-1);
}

DrumPads::~DrumPads() {
  Kit* k = nullptr;
  while (retireQ_.pop(k)) delete k;
  for (Kit* o : old_) delete o;
  delete mail_.load(std::memory_order_acquire);
  delete waiting_;
  delete current_;
}

// ---------------------------------------------------------------- control

bool DrumPads::setLayer(int pad, int layer, std::shared_ptr<const AudioBuffer> buffer, float velLo, float velHi) {
  if (pad < 0 || pad >= kPads || layer < 0 || layer >= kLayers) return false;
  Layer& l = kit_.pads[static_cast<size_t>(pad)][static_cast<size_t>(layer)];
  if (!buffer && !l.buffer) return false;
  if (buffer) l.buffer = std::move(buffer);
  l.lo = velLo;
  l.hi = velHi;
  publishKit();
  return true;
}

bool DrumPads::clearLayer(int pad, int layer) {
  if (pad < 0 || pad >= kPads || layer < 0 || layer >= kLayers) return false;
  Layer& l = kit_.pads[static_cast<size_t>(pad)][static_cast<size_t>(layer)];
  if (!l.buffer) return true;
  l = Layer{};
  publishKit();
  return true;
}

bool DrumPads::setInsert(int pad, int insert) {
  if (pad < 0 || pad >= kPads) return false;
  insert_[static_cast<size_t>(pad)].store(insert, std::memory_order_release);
  return true;
}

void DrumPads::publishKit() {
  delete mail_.exchange(new Kit(kit_), std::memory_order_acq_rel);  // one never taken is superseded
  flushParams();
}

void DrumPads::flushParams() {
  InstrumentBase::flushParams();
  Kit* k = nullptr;
  while (retireQ_.pop(k)) delete k;
}

// ---------------------------------------------------------------- audio

void DrumPads::adoptKits() {
  for (;;) {
    retireKits();
    if (!waiting_ && !(waiting_ = mail_.exchange(nullptr, std::memory_order_acq_rel))) return;
    const auto room = std::find(old_.begin(), old_.end(), nullptr);
    if (room == old_.end()) return;  // the fades of earlier swaps end first
    for (Voice& v : voices_) {
      if (!v.on || v.kit != current_) continue;
      const auto& layers = waiting_->pads[static_cast<size_t>(v.pad)];
      if (std::any_of(layers.begin(), layers.end(), [&](const Layer& l) { return l.buffer.get() == v.buf; }))
        v.kit = waiting_;  // the same sample: plays on
      else
        fadeVoice(v, chokeFrames_);
    }
    *room = current_;
    current_ = waiting_;
    waiting_ = nullptr;
  }
}

void DrumPads::retireKits() {
  for (Kit*& k : old_) {
    if (!k) continue;
    const bool read = std::any_of(voices_.begin(), voices_.end(), [&](const Voice& v) { return v.on && v.kit == k; });
    if (!read && retireQ_.push(k)) k = nullptr;
  }
}

void DrumPads::readInserts() {
  for (size_t p = 0; p < insert_.size(); ++p) padInsert_[p] = insert_[p].load(std::memory_order_acquire);
}

void DrumPads::beginExportHook() {  // no control thread writing: everything published counts
  clearVoices();
  do {
    flushParams();
    adoptKits();
  } while (waiting_ || mail_.load(std::memory_order_acquire));
  readInserts();
}

void DrumPads::beginBlock() {
  if (ctx().playing && !wasPlaying_) hitCount_ = 0;  // every Play hears the same noise
  wasPlaying_ = ctx().playing;
  if (!exporting()) {
    adoptKits();
    readInserts();
  }
  const bool idle = !sounding();
  for (size_t p = 0; p < routes_.size(); ++p) {
    if (idle) routes_[p] = Route{};
    routes_[p].to(padInsert_[p] < 0 ? ctx().insert : std::min(padInsert_[p], buses() - 1), fadeFrames_);
  }
}

void DrumPads::endBlock(int) {
  if (!exporting()) retireKits();
}

bool DrumPads::reaches(const bool* audible, int inserts, int insert) const {
  return std::any_of(padInsert_.begin(), padInsert_.end(), [&](int i) {
    if (i < 0) i = insert;
    return i < inserts && audible[i];
  });
}

void DrumPads::fadeVoice(Voice& v, int frames) {
  v.fadeStep = std::max(v.fadeStep, v.fade / static_cast<float>(frames + 1));
}

void DrumPads::padOn(int pad, float velocity) {
  if (pad < 0 || pad >= kPads || !(velocity >= 0.f && velocity <= 1.f)) return;
  Event e;
  e.pad = pad;
  e.vel = e.x.velocity = velocity;
  push(e);
}

void DrumPads::startNote(const Event& e) {
  if (e.pad >= 0) {
    hitPad(e.pad, e);
    return;
  }
  for (int p = 0; p < kPads; ++p)
    if (std::lround(pad(p, drumpads::kNote) * 127.f) == e.key) hitPad(p, e);
}

DrumPads::Voice& DrumPads::newVoice(int p, const Event& e) {
  Voice* slot = nullptr;
  for (Voice& v : voices_)
    if (!v.on) {
      slot = &v;
      break;
    }
  if (!slot) {  // more fades than spare slots: the oldest fading voice goes
    for (Voice& v : voices_)
      if (v.fadeStep > 0.f && (!slot || v.age < slot->age)) slot = &v;
    if (!slot) slot = &*std::min_element(voices_.begin(), voices_.end(), [](auto& a, auto& b) { return a.age < b.age; });
  }
  *slot = Voice{};
  slot->on = true;
  slot->age = ++counter_;
  slot->pad = p;
  slot->hit = hits_[static_cast<size_t>(p)];
  slot->choke = static_cast<int>(std::lround(pad(p, drumpads::kChoke) * 16.f));
  slot->gain = e.vel * e.volMul;
  slot->panOff = e.panOff;
  return *slot;
}

void DrumPads::hitPad(int p, const Event& e) {
  using namespace drumpads;
  const int choke = static_cast<int>(std::lround(pad(p, kChoke) * 16.f));
  const uint32_t hit = ++hits_[static_cast<size_t>(p)];
  ++hitCount_;
  for (Voice& v : voices_) {
    if (!v.on) continue;
    if (choke > 0 && v.choke == choke && v.frame > 0) fadeVoice(v, chokeFrames_);
    if (v.pad == p && hit - v.hit >= 2) fadeVoice(v, chokeFrames_);
  }
  const int source = static_cast<int>(std::lround(pad(p, kSource) * 15.f));
  const double semis = pad(p, kTune) * 48.0 - 24.0 + e.x.fine;
  const float d = pad(p, kDecay);
  if (source < kPieceCount) {
    Voice& v = newVoice(p, e);
    v.rng = scramble(hitCount_) | 1u;
    initPiece(v, source, semis, std::clamp(pad(p, kTone) + e.x.cutoffOff + ctx().levelModX, 0.f, 1.f),
              std::clamp(pad(p, kCharacter) + e.x.resOff + ctx().levelModY, 0.f, 1.f),
              0.25 * std::pow(16.0, static_cast<double>(d)) * e.x.releaseMul);
    return;
  }
  if (source != kSamples) return;
  const float vel = e.x.velocity;
  for (const Layer& l : current_->pads[static_cast<size_t>(p)]) {
    if (!l.buffer || !(vel >= l.lo && (vel < l.hi || l.hi >= 1.f))) continue;
    const AudioBuffer& b = *l.buffer;
    if (b.channels < 1 || b.data.empty() || b.frames < 1) continue;
    Voice& v = newVoice(p, e);
    v.piece = kSamples;
    v.kit = current_;
    v.buf = &b;
    v.srcL = b.data[0].data();
    v.srcR = b.data.size() > 1 ? b.data[1].data() : v.srcL;
    v.frames = std::min<int64_t>(b.frames, static_cast<int64_t>(b.data[0].size()));
    if (b.data.size() > 1) v.frames = std::min<int64_t>(v.frames, static_cast<int64_t>(b.data[1].size()));
    v.rate = semitones(semis);
    if (d < 0.5f) {
      const double sec = 2.0 * std::pow(2.0 * d, 3.0) / (1.0 - 2.0 * d) * e.x.releaseMul;
      v.envMul = static_cast<float>(std::exp(-6.907755278982137 / (std::max(0.005, sec) * sr_)));
    }
  }
}

void DrumPads::initPiece(Voice& v, int piece, double semis, float tone, float character, double decay) {
  using namespace drumpads;
  const double ps = semitones(semis), bright = 2.0 * tone - 1.0, c = character;
  const auto mul = [&](double sec) { return static_cast<float>(std::exp(-6.907755278982137 / (sec * sr_))); };
  const auto body = [&](int i, double hz, double amp, double sec) {
    v.dt[i] = hz * ps / sr_;
    v.amp[i] = static_cast<float>(amp);
    v.ampMul[i] = mul(sec * decay);
  };
  const auto sweep = [&](double depth, double sec) {
    v.sweep = static_cast<float>(depth);
    v.sweepMul = static_cast<float>(std::exp(-1.0 / (sec * sr_)));
  };
  const auto filter = [&](bool hp, double hz, double q) {
    v.highpass = hp;
    const double g = std::tan(kPi * std::clamp(hz, 20.0, 0.42 * sr_) / sr_), k = 1.0 / q;
    v.k = static_cast<float>(k);
    v.a1 = static_cast<float>(1.0 / (1.0 + g * (g + k)));
    v.a2 = static_cast<float>(g) * v.a1;
    v.a3 = static_cast<float>(g) * v.a2;
  };
  const auto hiss = [&](double noise, double metal, double sec) {
    v.noise = static_cast<float>(noise * noiseGain_);
    v.metal = static_cast<float>(metal);
    v.nEnv = 1.f;
    v.nMul = v.tailMul = mul(sec * decay);
  };
  for (int i = 0; i < 6; ++i) v.sqDt[i] = kMetalHz[i] * ps / sr_;
  v.piece = piece;
  v.attack = 1.f;
  switch (piece) {
    case kPieceKick:  // character: click and drive
      v.gain *= 0.92f;
      body(0, 50.0 * std::exp2(0.5 * bright), 0.9, 0.55);
      sweep(3.0 + 3.0 * c, 0.02);
      hiss(0.8 * c, 0.0, 0.02 / decay);
      filter(false, 3000.0 * std::exp2(bright), 0.8);
      v.drive = static_cast<float>(1.0 + 2.0 * c);
      break;
    case kPieceSnare:  // character: from the drum to the wires
      body(0, 185.0, 0.75 - 0.5 * c, 0.16);
      body(1, 330.0, 0.45 - 0.3 * c, 0.1);
      sweep(0.4, 0.012);
      hiss(0.35 + 0.7 * c, 0.0, 0.22);
      filter(true, 1600.0 * std::exp2(1.5 * bright), 0.8);
      break;
    case kPieceClap:  // character: how far apart the hands are
      hiss(2.4, 0.0, 0.25);
      filter(false, 1200.0 * std::exp2(bright), 1.4);
      v.bursts = 3;
      v.burstEvery = std::max(1, static_cast<int>((0.005 + 0.012 * c) * sr_));
      v.nMul = mul(0.02);
      break;
    case kPieceClosedHat:
    case kPieceOpenHat:  // character: from metal to noise
      hiss(1.1 * c, 2.6 * (1.0 - c), piece == kPieceOpenHat ? 0.6 : 0.09);
      filter(true, 7000.0 * std::exp2(0.8 * bright), 1.0);
      break;
    case kPieceTom:  // character: skin noise and sweep
      body(0, 120.0, 0.85, 0.45);
      body(1, 180.0, 0.12, 0.2);
      sweep(0.3 + 0.8 * c, 0.04);
      hiss(0.6 * c, 0.0, 0.05);
      filter(false, 900.0 * std::exp2(1.5 * bright), 0.8);
      break;
    case kPieceRim:  // character: noise
      body(0, 1700.0 * std::exp2(0.5 * bright), 0.6, 0.03);
      body(1, 480.0, 0.55, 0.05);
      hiss(0.9 * c, 0.0, 0.02);
      filter(false, 3500.0 * std::exp2(bright), 1.0);
      break;
    case kPieceCowbell:  // character: how nasal it is
      hiss(0.0, 1.0, 0.35);
      for (int i = 0; i < 4; ++i) v.sqDt[i] = 0.0;  // the last two only
      filter(false, 1100.0 * std::exp2(bright), 0.8 + 2.0 * c);
      v.metal = 2.2f;
      break;
    case kPieceCrash:  // character: from metal to noise
      v.gain *= 0.54f;  // level with the snare
      hiss(0.4 + 0.7 * c, 1.8 * (1.0 - 0.8 * c), 2.0);
      filter(true, 4500.0 * std::exp2(0.8 * bright), 0.8);
      break;
    default:  // shaker; character: slower strokes
      hiss(2.0, 0.0, 0.1);
      filter(false, 6500.0 * std::exp2(0.7 * bright), 1.2);
      v.attack = 0.f;
      v.attackStep = static_cast<float>(1.0 / ((0.003 + 0.03 * c) * std::min(1.0, decay) * sr_));
      break;
  }
}

bool DrumPads::renderPiece(Voice& v, float* out, int n, double factor) {
  for (int f = 0; f < n; ++f) {
    float y = 0.f;
    const double bend = factor * (1.0 + v.sweep);
    for (int i = 0; i < 2; ++i) {
      if (v.amp[i] < kSilent) continue;
      y += synth::sineAt(v.phase[i]) * v.amp[i];
      v.amp[i] *= v.ampMul[i];
      v.phase[i] += std::min(v.dt[i] * bend, 0.45);
      if (v.phase[i] >= 1.0) v.phase[i] -= 1.0;
    }
    v.sweep *= v.sweepMul;
    if (v.nEnv > kSilent) {
      float x = 0.f;
      if (v.noise > 0.f) {
        v.rng ^= v.rng << 13;
        v.rng ^= v.rng >> 17;
        v.rng ^= v.rng << 5;
        x = static_cast<float>(static_cast<int32_t>(v.rng)) * (v.noise / 2147483648.f);
      }
      if (v.metal > 0.f) {
        float m = 0.f;
        for (int i = 0; i < 6; ++i) {
          if (v.sqDt[i] == 0.0) continue;
          const double dt = std::min(v.sqDt[i] * factor, 0.45);
          double half = v.sqPhase[i] + 0.5;
          if (half >= 1.0) half -= 1.0;
          m += (v.sqPhase[i] < 0.5 ? 1.f : -1.f) + synth::polyBlep(v.sqPhase[i], dt) - synth::polyBlep(half, dt);
          v.sqPhase[i] += dt;
          if (v.sqPhase[i] >= 1.0) v.sqPhase[i] -= 1.0;
        }
        x += m * v.metal * (1.f / 6.f);
      }
      const float v3 = x - v.ic2, bp = v.a1 * v.ic1 + v.a2 * v3, lp = v.ic2 + v.a2 * v.ic1 + v.a3 * v3;
      v.ic1 = 2.f * bp - v.ic1;
      v.ic2 = 2.f * lp - v.ic2;
      if (v.attack < 1.f) v.attack = std::min(1.f, v.attack + v.attackStep);
      y += (v.highpass ? x - v.k * bp - lp : v.k * bp) * v.nEnv * v.attack;
      v.nEnv *= v.nMul;
      if (v.bursts > 0 && (v.frame + f + 1) % v.burstEvery == 0) {  // clap: the next hand
        v.nEnv = 1.f;
        if (--v.bursts == 0) v.nMul = v.tailMul;
      }
    } else if (v.amp[0] < kSilent && v.amp[1] < kSilent && std::fabs(v.dc) < kSilent) {  // DC filter settled too
      return false;
    }
    y = std::tanh(y * v.drive);
    v.dc += (y - v.dc) * dcA_;
    out[f] = y - v.dc;
  }
  return true;
}

bool DrumPads::renderSample(Voice& v, float* l, float* r, int n, double factor) {
  const double rate = v.rate * factor;
  const int64_t last = v.frames - 1;
  for (int f = 0; f < n; ++f) {
    const int64_t i = static_cast<int64_t>(v.pos);
    if (i > last || v.env < kSilent) return false;
    const int64_t j = std::min(i + 1, last);
    const float w = static_cast<float>(v.pos - static_cast<double>(i));
    l[f] = (v.srcL[i] + (v.srcL[j] - v.srcL[i]) * w) * v.env;
    r[f] = (v.srcR[i] + (v.srcR[j] - v.srcR[i]) * w) * v.env;
    v.env *= v.envMul;
    v.pos += rate;
  }
  return true;
}

void DrumPads::renderSpan(int at, int n) {
  using namespace drumpads;
  const double factor = semitones(pitchOffset());
  const double out = 1.25 * s(kOutput) * ctx().volume;
  used_.fill(false);
  float gainL[kPads], gainR[kPads];
  for (Voice& v : voices_) {
    if (!v.on) continue;
    const size_t p = static_cast<size_t>(v.pad);
    const double volume = out * 1.25 * s(v.pad * kStride + kVolume);
    const double pan = static_cast<double>(ctx().pan) + s(v.pad * kStride + kPan) * 2.0 - 1.0;
    if (!used_[p]) {
      used_[p] = true;
      std::fill_n(padL_[p], n, 0.f);
      std::fill_n(padR_[p], n, 0.f);
      panGains(volume, pan, gainL[p], gainR[p], ctx().panLaw);
    }
    float gl = gainL[p], gr = gainR[p];
    if (v.panOff != 0.f) panGains(volume, pan + v.panOff, gl, gr, ctx().panLaw);
    gl *= v.gain;
    gr *= v.gain;
    float l[kTick] = {}, r[kTick] = {};
    const bool sample = v.piece == kSamples;
    if (!(sample ? renderSample(v, l, r, n, factor) : renderPiece(v, l, n, factor))) v.on = false;
    const float* right = sample ? r : l;
    for (int f = 0; f < n; ++f) {
      if (v.fadeStep > 0.f) {
        v.fade -= v.fadeStep;
        if (v.fade <= 0.f) {
          v.on = false;
          break;
        }
      }
      padL_[p][f] += l[f] * gl * v.fade;
      padR_[p][f] += right[f] * gr * v.fade;
    }
    v.frame += n;
  }
  for (size_t p = 0; p < routes_.size(); ++p) {
    if (used_[p]) mix(routes_[p], padL_[p], padR_[p], at, n);
    else routes_[p].xfade = std::max(0, routes_[p].xfade - n);
  }
}

// Every span went to the pads' buses already.
void DrumPads::finishChunk(int n) { out_.xfade = std::max(0, out_.xfade - n); }

void DrumPads::releaseVoices() {
  for (Voice& v : voices_)
    if (v.on) fadeVoice(v, fadeFrames_);
}

void DrumPads::clearVoices() {
  for (Voice& v : voices_) v.on = false;
  routes_.fill(Route{});
  hits_.fill(0);
  counter_ = 0;
  hitCount_ = 0;
}

bool DrumPads::sounding() const {
  return std::any_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; });
}

// A sample may hold silence before its end: like the sampler, it holds the
// export's tail while it plays.
bool DrumPads::rising() const {
  return std::any_of(voices_.begin(), voices_.end(),
                     [](const Voice& v) { return v.on && v.piece == drumpads::kSamples && v.gain > 0.f; });
}

int DrumPads::activeVoices() const {
  return static_cast<int>(
      std::count_if(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on && v.fadeStep == 0.f; }));
}

}  // namespace musian
