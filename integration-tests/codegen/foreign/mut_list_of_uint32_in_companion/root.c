#include "root.strat.h"

void add_step(strat_uint32_buffer *items, uint32_t step) {
  if (items->length > 0) {
    items->data[0] += step;
  }
}

uint32_t first_item(strat_uint32_list items) {
  return items.length > 0 ? items.data[0] : 0;
}
