#include "root.strat.h"

void append_ones(strat_int32_buffer *numbers, uint64_t count) {
  for (uint64_t index = 0; index < count; index++) numbers->data[numbers->length++] = 1;
}
