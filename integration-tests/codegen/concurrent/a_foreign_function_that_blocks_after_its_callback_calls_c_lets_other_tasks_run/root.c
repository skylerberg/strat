#include "root.strat.h"

#include <time.h>

static int is_released;

int32_t add_one(int32_t value) { return value + 1; }

int32_t await_release(strat_callback_int32_int32 prepare) {
  int32_t prepared = prepare.call(prepare.context, 41);
  const struct timespec pause = { .tv_nsec = 1000000 };
  for (int32_t round = 0; round < 60000; round++) {
    if (__atomic_load_n(&is_released, __ATOMIC_SEQ_CST)) return prepared;
    nanosleep(&pause, NULL);
  }
  return -1;
}

void release_waiter(void) { __atomic_store_n(&is_released, 1, __ATOMIC_SEQ_CST); }
