#include "root.strat.h"

int32_t accumulate(int32_t count, strat_callback_int32_int32 step) {
  int32_t total = 0;
  for (int32_t index = 0; index < count; index++) {
    total += step.call(step.context, index);
  }
  return total;
}

int32_t compute_blocking(int32_t value) { return value * 2; }

int32_t compute_fast(int32_t value) { return value * 3; }
