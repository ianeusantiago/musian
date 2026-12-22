#include "instruments/instrument.h"

#include <limits>
#include <span>

#include "instruments/drum_pads.h"
#include "instruments/kick.h"
#include "instruments/tri_osc.h"
#include "synth/synth_engine.h"

namespace musian {

namespace {
std::span<const float> defaultsOf(int type) {
  switch (type) {
    case Instrument::kSynth: return synth::kDefaults;
    case Instrument::kKick: return kick::kDefaults;
    case Instrument::kTriOsc: return triosc::kDefaults;
    case Instrument::kDrumPads: return drumpads::kDefaults;
    default: return {};
  }
}
}  // namespace

std::shared_ptr<Instrument> createInstrument(int type, int sampleRate) {
  switch (type) {
    case Instrument::kSynth: return std::make_shared<synth::SynthEngine>(sampleRate);
    case Instrument::kKick: return std::make_shared<Kick>(sampleRate);
    case Instrument::kTriOsc: return std::make_shared<TriOsc>(sampleRate);
    case Instrument::kDrumPads: return std::make_shared<DrumPads>(sampleRate);
    default: return nullptr;
  }
}

int instrumentParamCount(int type) {
  const auto d = defaultsOf(type);
  return d.empty() ? -1 : static_cast<int>(d.size());
}

float instrumentParamDefault(int type, int param) {
  const auto d = defaultsOf(type);
  return param >= 0 && param < static_cast<int>(d.size()) ? d[static_cast<size_t>(param)]
                                                          : std::numeric_limits<float>::quiet_NaN();
}

}  // namespace musian
