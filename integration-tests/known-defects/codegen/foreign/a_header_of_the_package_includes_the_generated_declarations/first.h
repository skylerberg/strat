#ifndef FIRST_H
#define FIRST_H

#include "root.strat.h"

static inline int32_t read_first(strat_int32_list items) { return items.length > 0 ? items.data[0] : 0; }

#endif
