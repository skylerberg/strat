#include "root.strat.h"
#include <stdlib.h>

struct counter { int32_t value; };

static int32_t releases;

counter *new_counter(int32_t start) {
  if (start < 0) return NULL;
  counter *created = malloc(sizeof *created);
  if (created != NULL) created->value = start;
  return created;
}

int32_t increment(counter *counter) { return ++counter->value; }

void free_counter(counter *counter) {
  releases++;
  free(counter);
}

int32_t close_counter(counter *counter) {
  int32_t value = counter->value;
  free_counter(counter);
  return value;
}

int32_t count_releases(void) { return releases; }
