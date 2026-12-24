#include "root.strat.h"

static volatile int32_t state;

__attribute__((constructor)) static void prepare(void) { state = 7; }

int32_t probe(void) { return state; }
