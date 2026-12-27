#include <stdlib.h>

#include "root.strat.h"

struct task_counter {
  int64_t value;
};

int64_t blocking_double(int64_t value) {
  return value * 2;
}

int64_t fast_negate(int64_t value) {
  return -value;
}

struct task_counter *make_counter(int64_t value) {
  struct task_counter *counter = malloc(sizeof *counter);
  if (counter == NULL) return NULL;
  counter->value = value;
  return counter;
}

int64_t read_counter(struct task_counter *counter) {
  return counter->value;
}

void free_counter(struct task_counter *counter) {
  free(counter);
}
