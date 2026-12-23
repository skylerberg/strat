#include "root.strat.h"

static bool is_taken[2];

int32_t take_slot(void) {
  for (int32_t slot = 0; slot < 2; slot++) {
    if (!is_taken[slot]) {
      is_taken[slot] = true;
      return slot;
    }
  }
  return -1;
}

int32_t read_slot(int32_t slot) { return slot; }

void free_slot(int32_t slot) { is_taken[slot] = false; }

int32_t count_free(void) { return !is_taken[0] + !is_taken[1]; }
