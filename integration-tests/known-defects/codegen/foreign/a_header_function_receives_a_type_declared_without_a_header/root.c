#include "root.strat.h"
#include <stdlib.h>

struct block { int32_t value; };

block *new_block(void) { return calloc(1, sizeof(block)); }

void release_block(block *released) { free(released); }
