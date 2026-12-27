#include "root.strat.h"
#include <stdlib.h>

struct tracker { int32_t id; };

static int32_t release_count = 0;

void reset_tracker(void) {
  release_count = 0;
}

tracker *new_tracker(int32_t id) {
  tracker *t = malloc(sizeof *t);
  if (t != NULL) t->id = id;
  return t;
}

int32_t read_tracker(tracker *t) {
  return t->id;
}

void free_tracker(tracker *t) {
  release_count++;
  free(t);
}

int32_t get_release_count(void) {
  return release_count;
}
