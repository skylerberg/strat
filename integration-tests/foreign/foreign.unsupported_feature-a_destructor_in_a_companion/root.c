#include "root.strat.h"

static volatile int32_t state;

__attribute__((destructor)) static void finish(void) { state = 7; }

int32_t probe(void) { return state; }
