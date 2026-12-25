#include "root.strat.h"

struct wide { int64_t parts[4]; };

static struct wide state;

int32_t probe(void) {
  struct wide seen;
  __atomic_load(&state, &seen, __ATOMIC_SEQ_CST);
  return (int32_t)seen.parts[0];
}
