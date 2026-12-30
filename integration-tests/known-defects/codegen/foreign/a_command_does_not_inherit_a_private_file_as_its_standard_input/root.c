#include "root.strat.h"

#include <unistd.h>

void close_standard_input(void) {
  close(0);
}
