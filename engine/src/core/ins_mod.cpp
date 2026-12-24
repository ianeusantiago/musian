#include "core/ins_mod.h"

namespace musian {

namespace {
constexpr double kShortSec = 2.0;  // delay/hold, LFO delay/attack (Musian Synth)
constexpr double kLongSec = 10.0;  // attack/decay/release

double stageFrames(float v, double maxSec, bool tempo, double fpb, int sr) {
  const double t = maxSec * static_cast<double>(v) * v * v;
  return tempo ? (fpb > 0.0 ? t * fpb : 0.0) : t * sr;
}
double incOf(double frames) { return frames >= 1.0 ? 1.0 / frames : 2.0; }

double lfoHzOf(const InsLfo& l, double fpb, int sr) {
  if (!l.tempo) return 0.05 * std::pow(400.0, static_cast<double>(l.speed));
  if (!(fpb > 0.0)) return 0.0;
  const double bars = 8.0 * std::pow(128.0, -static_cast<double>(l.speed));
  return sr / (bars * 4.0 * fpb);
}
}  // namespace

void InsVoice::noteOff() {
  for (InsEnvState& e : env) {
    if (e.stage < 1 || e.stage > 5) continue;
    e.from = e.level;
    e.pos = 0.0;
    e.stage = 6;
  }
}

void InsBlock::setup(const InsParams& ip, const InsVoice& v, float baseX, float baseY, double fpb, int sr,
                     float relMul, int outFrames) {
  p_ = &ip;
  sr_ = sr;
  baseX_ = baseX;
  baseY_ = baseY;
  any = false;
  for (int t = 0; t < InsParams::kTargets; ++t) {
    envOn[t] = t != InsParams::kPan && ip.env[static_cast<size_t>(t)].on;
    lfoOn_[t] = ip.lfo[static_cast<size_t>(t)].amount != 0.f;
    any = any || envOn[t] || lfoOn_[t];
  }
  filter = v.filterOn || ip.filterType != 0 || baseX_ < 1.f || baseY_ > 0.f ||
           (envOn[InsParams::kModX] && ip.env[InsParams::kModX].amount != 0.f) ||
           (envOn[InsParams::kModY] && ip.env[InsParams::kModY].amount != 0.f) || lfoOn_[InsParams::kModX] ||
           lfoOn_[InsParams::kModY];
  any = any || filter;
  for (const InsEnvState& e : v.env) any = any || (e.stage != 0 && e.stage != 7);
  if (any)
    for (int t = 0; t < InsParams::kTargets; ++t) {
      const InsEnvelope& e = ip.env[static_cast<size_t>(t)];
      const float len[7] = {0.f, e.delay, e.attack, e.hold, e.decay, 0.f, e.release};
      const double mx[7] = {0, kShortSec, kLongSec, kShortSec, kLongSec, 0, kLongSec};
      for (int st = 1; st < 7; ++st) envInc_[t][st] = incOf(stageFrames(len[st], mx[st], e.tempo, fpb, sr));
      // The volume release is never shorter than the declick-out ramp
      // (declick "none" keeps an instant release).
      if (t == InsParams::kVolume)
        envInc_[t][6] = incOf(std::max(stageFrames(e.release, kLongSec, e.tempo, fpb, sr) * static_cast<double>(relMul),
                                       static_cast<double>(outFrames)));
      const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
      lfoInc_[t] = lfoHzOf(l, fpb, sr) / sr;
      lfoD_[t] = stageFrames(l.delay, kShortSec, false, fpb, sr);
      lfoA_[t] = stageFrames(l.attack, kShortSec, false, fpb, sr);
    }
  smooth_ = 1.f - std::exp(-1.f / (0.002f * static_cast<float>(sr)));
  type_ = std::clamp(ip.filterType, 0, 7);
}

void InsBlock::onset(InsVoice& v, int f, const double* global) const {
  v.lfoInit = true;
  for (int t = 0; t < InsParams::kTargets; ++t) {
    if (envOn[t]) {
      InsEnvState& e = v.env[static_cast<size_t>(t)];
      e.level = e.from = 0.f;
      e.pos = 0.0;
      e.stage = envInc_[t][1] < 1.0 ? 1 : 2;
    }
    double ph = 0.0;
    if (p_->lfo[static_cast<size_t>(t)].global && global) {
      ph = global[t];
      for (int i = 0; i < f; ++i) {
        ph += lfoInc_[t];
        wrap(ph);
      }
    }
    v.lfoPhase[static_cast<size_t>(t)] = ph;
  }
}

bool insHasGlobalLfo(const InsParams& p) {
  return std::any_of(p.lfo.begin(), p.lfo.end(), [](const InsLfo& l) { return l.global && l.amount != 0.f; });
}

void insAdvanceGlobal(const InsParams& p, std::array<double, InsParams::kTargets>& phase, int n, double fpb, int sr) {
  for (int t = 0; t < InsParams::kTargets; ++t) {
    const InsLfo& l = p.lfo[static_cast<size_t>(t)];
    if (!l.global || l.amount == 0.f) continue;
    const double inc = lfoHzOf(l, fpb, sr) / sr;
    double& ph = phase[static_cast<size_t>(t)];
    for (int i = 0; i < n; ++i) {
      ph += inc;
      ph -= std::floor(ph);
    }
  }
}

}  // namespace musian
