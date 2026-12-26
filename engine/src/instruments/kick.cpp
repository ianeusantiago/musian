#include "instruments/kick.h"

#include "synth/oscillator.h"

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr float kSilent = 1e-5f;  // -100 dB
constexpr float kLevel = 0.88f;    // the default kick, click included, peaks just under 0 dBFS

// 4x decimator: Kaiser-windowed sinc, 65 taps, -6 dB at 0.115 of the 4x rate
// (22 kHz at 48 kHz).
const std::array<float, 65>& decimator() {
  static const std::array<float, 65> h = [] {
    const auto bessel = [](double x) {
      double sum = 1.0, term = 1.0;
      for (int k = 1; k < 40; ++k) sum += term *= (x / (2.0 * k)) * (x / (2.0 * k));
      return sum;
    };
    constexpr double kBeta = 6.0, kCut = 0.115;
    std::array<double, 65> d{};
    double total = 0.0;
    for (int i = 0; i < 65; ++i) {
      const double x = i - 32;
      const double w = bessel(kBeta * std::sqrt(1.0 - (x / 33.0) * (x / 33.0))) / bessel(kBeta);
      d[static_cast<size_t>(i)] = w * (x == 0.0 ? 2.0 * kCut : std::sin(2.0 * kPi * kCut * x) / (kPi * x));
      total += d[static_cast<size_t>(i)];
    }
    std::array<float, 65> out{};
    for (size_t i = 0; i < 65; ++i) out[i] = static_cast<float>(d[i] / total);
    return out;
  }();
  return h;
}
}  // namespace

Kick::Kick(int sampleRate)
    : InstrumentBase(sampleRate, kick::kDefaults),
      clickMul_(static_cast<float>(std::exp(-1.0 / (0.0015 * sr_)))),
      noiseGain_(static_cast<float>(std::sqrt(sr_ / 48000.0) / 2147483648.0)),  // as loud per Hz at every rate
      dcA_(static_cast<float>(1.0 - std::exp(-2.0 * kPi * 5.0 / sr_))),
      retrigger_(std::max(1, sr_ / 500)) {
  (void)synth::sineTable();  // built here, not on the audio thread
  (void)decimator();
}

void Kick::fadeVoice(Voice& v, int frames) {
  v.fadeStep = std::max(v.fadeStep, v.fade / static_cast<float>(frames));  // the quicker fade wins
}

void Kick::startNote(const Event& e) {
  Voice* free = nullptr;
  Voice* oldest = &voices_[0];
  for (Voice& v : voices_) {
    if (v.on && v.frame <= kLead) v.on = false;  // two hits on one frame: the last wins
    if (v.on) fadeVoice(v, retrigger_);
    else free = &v;
    if (v.age < oldest->age) oldest = &v;
  }
  Voice& v = free ? *free : *oldest;
  v = Voice{};
  v.on = true;
  v.age = ++counter_;
  v.target = e.pitch;
  v.cur = e.x.porta ? e.x.portaFrom : e.pitch;
  v.fine = e.x.fine;
  v.color = e.x.color;
  v.vel = e.vel;
  v.volMul = e.volMul;
  v.panOff = e.panOff;
  v.relMul = e.x.releaseMul;
  v.modX = e.x.cutoffOff;
  v.modY = e.x.resOff;
  v.rng = 0x9E3779B9u;
  v.cEnv = 1.f;
  control(v);
  if (e.x.porta) v.glideStep = (v.target - v.cur) / e.x.portaFrames;
  core(v, 1);
  for (int i = 0; i < kLead; ++i) core(v, kOver);
}

void Kick::startSlide(const Event& e) {
  for (Voice& v : voices_) {
    if (!v.on || v.fadeStep > 0.f || v.color != e.x.color) continue;
    v.target = e.pitch;
    v.glideStep = (v.target - v.cur) / static_cast<double>(e.len);
  }
}

void Kick::releaseVoices() {
  for (Voice& v : voices_)
    if (v.on) fadeVoice(v, fadeFrames_);
}

void Kick::clearVoices() {
  for (Voice& v : voices_) v.on = false;
  counter_ = 0;
  dcL_ = dcR_ = 0.f;
}

bool Kick::sounding() const {
  return dcL_ != 0.f || dcR_ != 0.f || std::any_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; });
}

void Kick::control(Voice& v) {
  using namespace kick;
  if (v.glideStep != 0.0) {
    v.cur += v.glideStep * kTick;
    if ((v.glideStep > 0) == (v.cur >= v.target)) {
      v.cur = v.target;
      v.glideStep = 0.0;
    }
  }
  const double semis = (t(kKeyTrack) >= 0.5f ? v.cur - 72.0 : v.fine) + pitchOffset();
  const double scale = semis != 0.0 ? std::exp2(semis / 12.0) : 1.0;
  const double rate = static_cast<double>(sr_) * kOver;
  const auto hz = [&](double f) { return std::min(f * scale, 0.35 * sr_) / rate; };
  v.fLo = hz(minHz(s(kMinFreq)));
  v.fSpan = hz(maxHz(std::clamp(s(kMaxFreq) + v.modX + ctx().levelModX, 0.f, 1.f))) - v.fLo;
  v.fMul = std::exp(-5.0 / (freqDecaySec(s(kFreqDecay)) * rate));
  v.aMul = std::exp(-6.907755278982137 / (volDecaySec(s(kVolDecay)) * v.relMul * rate));
  v.hold = static_cast<int64_t>(holdSec(s(kHold)) * sr_);
  const double g = driveGain(std::clamp(s(kDrive) + v.modY + ctx().levelModY, 0.f, 1.f));
  v.drive = g < 1e-3 ? 0.f : static_cast<float>(g);
  v.driveInv = v.drive > 0.f ? static_cast<float>(1.0 / std::tanh(g)) : 1.f;
  const double w = std::tan(kPi * std::min(clickHz(s(kClickTone)), 0.4 * sr_) / sr_);
  v.a1 = static_cast<float>(1.0 / (1.0 + w * (w + 1.0)));  // Q 1
  v.a2 = static_cast<float>(w) * v.a1;
  v.a3 = static_cast<float>(w) * v.a2;
}

void Kick::core(Voice& v, int samples) {
  if (samples == kOver) {
    if (v.frame > 0 && v.frame % kTick == 0) control(v);
    ++v.frame;
  }
  const bool decaying = v.frame > v.hold;
  for (int i = 0; i < samples; ++i) {
    float x = synth::sineAt(v.phase) * static_cast<float>(v.aEnv);
    if (v.drive > 0.f) x = std::tanh(v.drive * x) * v.driveInv;
    v.ring[static_cast<size_t>(v.at)] = v.ring[static_cast<size_t>(v.at + kRing)] = x;
    v.at = (v.at + 1) % kRing;
    v.phase += v.fLo + v.fSpan * v.fEnv;
    v.phase -= static_cast<double>(static_cast<int>(v.phase));
    v.fEnv *= v.fMul;
    if (decaying) v.aEnv *= v.aMul;
  }
}

void Kick::renderSpan(int at, int n) {
  const auto& h = decimator();
  if (tickPos() == 0 && std::fabs(dcL_) < 1e-6f && std::fabs(dcR_) < 1e-6f &&
      std::none_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; }))
    dcL_ = dcR_ = 0.f;
  if (!sounding()) return;
  float* L = bufL_.data() + at;
  float* R = bufR_.data() + at;
  const float click = s(kick::kClick);
  for (Voice& v : voices_) {
    if (!v.on) continue;
    const float gain = kLevel * 1.25f * s(kick::kOutput) * (1.f - s(kick::kVelSens) * (1.f - v.vel)) * v.volMul;
    panGains(static_cast<double>(ctx().volume) * gain, static_cast<double>(ctx().pan) + v.panOff, v.gL, v.gR,
             ctx().panLaw);
    for (int f = 0; f < n; ++f) {
      const float* w = v.ring.data() + ((v.at - kTaps + kRing) % kRing);
      float x = 0.f;
      for (int i = 0; i < kTaps; ++i) x += w[i] * h[static_cast<size_t>(i)];
      core(v, kOver);
      if (v.cEnv > kSilent) {
        v.rng ^= v.rng << 13;
        v.rng ^= v.rng >> 17;
        v.rng ^= v.rng << 5;
        const float in = static_cast<float>(static_cast<int32_t>(v.rng)) * noiseGain_ * v.cEnv;
        const float v3 = in - v.ic2, bp = v.a1 * v.ic1 + v.a2 * v3, lp = v.ic2 + v.a2 * v.ic1 + v.a3 * v3;
        v.ic1 = 2.f * bp - v.ic1;
        v.ic2 = 2.f * lp - v.ic2;
        v.cEnv *= clickMul_;
        x += click * std::tanh(3.f * bp);
      }
      if (v.fadeStep > 0.f) {
        v.fade -= v.fadeStep;
        if (v.fade <= 0.f) {
          v.on = false;
          break;
        }
        x *= v.fade;
      }
      L[f] += x * v.gL;
      R[f] += x * v.gR;
      if (v.aEnv * std::max(1.f, v.drive * v.driveInv) < kSilent) {
        v.on = false;
        break;
      }
    }
  }
  // Fast rolls repeat the first (positive) half cycle: take the offset out.
  for (int f = 0; f < n; ++f) {
    dcL_ += (L[f] - dcL_) * dcA_;
    dcR_ += (R[f] - dcR_) * dcA_;
    L[f] -= dcL_;
    R[f] -= dcR_;
  }
}

}  // namespace musian
