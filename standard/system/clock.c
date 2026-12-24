#include "clock.strat.h"

#include <time.h>

bool read_clock(bool is_monotonic, int64_t *seconds, int64_t *nanoseconds) {
  struct timespec now;
  if (clock_gettime(is_monotonic ? CLOCK_MONOTONIC : CLOCK_REALTIME, &now) != 0) return false;
  *seconds = now.tv_sec;
  *nanoseconds = now.tv_nsec;
  return true;
}
