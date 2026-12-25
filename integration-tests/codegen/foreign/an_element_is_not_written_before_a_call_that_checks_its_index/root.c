#include "root.strat.h"

#include <stdlib.h>

void leave_unless_below(uint64_t index, uint64_t count) {
  if (index >= count) exit(0);
}
