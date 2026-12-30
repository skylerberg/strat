#include "root.strat.h"

#include <unistd.h>

void close_standard_input_and_output(void) {
  close(0);
  close(1);
}
