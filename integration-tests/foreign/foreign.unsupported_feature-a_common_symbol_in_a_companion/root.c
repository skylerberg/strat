#include "root.strat.h"

__attribute__((common)) int32_t shared;

int32_t probe(void) { return ++shared; }
