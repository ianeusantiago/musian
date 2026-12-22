#include "instruments/instrument.h"

#include "synth/synth_engine.h"

namespace musian {

std::shared_ptr<Instrument> createInstrument(int type, int sampleRate) {
  switch (type) {
    case Instrument::kSynth: return std::make_shared<synth::SynthEngine>(sampleRate);
    default: return nullptr;
  }
}

}  // namespace musian
