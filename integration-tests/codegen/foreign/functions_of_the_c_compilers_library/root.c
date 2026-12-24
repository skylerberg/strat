#include <complex.h>
#include <stdlib.h>

#include "root.strat.h"

int64_t divide_wide(int64_t high, int64_t divisor) {
  volatile __int128 dividend = (__int128)high << 64, by = divisor;
  return (int64_t)((dividend / by) >> 32);
}

double divide_complex(double real, double imaginary) {
  volatile double _Complex left = CMPLX(real, imaginary), right = CMPLX(imaginary, real);
  return cimag(left / right);
}

static void leave(void) {}

bool register_handler(void) { return atexit(leave) == 0; }
