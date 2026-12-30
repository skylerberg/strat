#include "root.strat.h"

int32_t shared(void);

int32_t one(void) { return shared(); }
