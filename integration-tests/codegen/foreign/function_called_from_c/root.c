#include "root.strat.h"

int32_t sum_with(int32_t count, strat_callback_int32_int32 measure) {
  int32_t sum = 0;
  for (int32_t index = 0; index < count; index++) sum += measure.call(measure.context, index);
  return sum;
}

static strat_callback_int32 step;

void store_step(strat_callback_int32 given) { step = given; }

int32_t run_step(void) { return step.call(step.context); }
