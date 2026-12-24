#include "root.strat.h"

static _Thread_local int32_t counter;

int32_t probe(void) { return ++counter; }
