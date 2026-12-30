#include "root.strat.h"
#include <stdlib.h>

struct counter { int32_t value; };

static int32_t releases;

counter *new_counter(int32_t start) {
  counter *created = malloc(sizeof *created);
  if (created != NULL) created->value = start;
  return created;
}

void free_counter(counter *counter) {
  releases++;
  free(counter);
}

int32_t count_releases(void) { return releases; }
