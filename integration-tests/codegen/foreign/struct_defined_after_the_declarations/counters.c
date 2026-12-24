#include "counters.strat.h"

#include <stdlib.h>

struct counter { int32_t value; };

struct counter *new_counter(int32_t start) {
  struct counter *created = malloc(sizeof *created);
  if (created != NULL) created->value = start;
  return created;
}

int32_t read_counter(struct counter *counter) { return counter->value; }

void free_counter(struct counter *counter) { free(counter); }
