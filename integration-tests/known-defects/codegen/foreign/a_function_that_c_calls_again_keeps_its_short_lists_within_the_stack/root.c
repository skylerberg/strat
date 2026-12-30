#include "root.strat.h"

static strat_callback_uint64_uint64 step;

void store_step(strat_callback_uint64_uint64 given) { step = given; }

uint64_t run_step(uint64_t depth) { return step.call(step.context, depth); }
