#include "root.strat.h"

int32_t level(void) { return 1; }

__attribute__((weak)) int32_t scale(void) { return 10; }

__attribute__((weak)) int32_t limit(void) { return 100; }

int32_t read_root(void) { return level() + scale() + limit(); }
