#include "fx/visualizer.h"

namespace musian {

VisualizerFx::VisualizerFx() {
  setParam(1, 0.23137822f);  // log(4) / log(400)
  setParam(2, 1.f);
  setParam(3, 0.5f);
  setParam(5, 1.f);
  setParam(6, 0.5f);
}

}  // namespace musian
