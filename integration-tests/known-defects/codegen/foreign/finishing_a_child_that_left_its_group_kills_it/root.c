#include "root.strat.h"

#include <unistd.h>

void leave_the_group_and_write_twice(void) {
  if (setpgid(0, getpgid(getppid())) != 0) return;
  if (write(1, "x", 1) != 1) return;
  sleep(2);
  if (write(1, "y", 1) != 1) return;
}
