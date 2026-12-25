#include "second.strat.h"

__attribute__((weak)) int32_t level(void) { return 2; }

int32_t scale(void) { return 20; }

__attribute__((weak)) int32_t limit(void) { return 200; }

int32_t read_second(void) { return level() + scale() + limit(); }
