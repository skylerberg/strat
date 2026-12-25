#include "root.strat.h"

int32_t test_bit(strat_callback_bool_int32 visit, int32_t bits) { return visit.call(visit.context, bits & 4); }
