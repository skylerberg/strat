#include <stdatomic.h>

#include "root.strat.h"

static _Atomic int32_t total;

int32_t add(int32_t amount) { return atomic_fetch_add(&total, amount) + amount; }
