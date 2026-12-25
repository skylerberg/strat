#include "reader.strat.h"

struct counter { int32_t value; };

int32_t double_counter(struct counter *counter) { return counter->value * 2; }
