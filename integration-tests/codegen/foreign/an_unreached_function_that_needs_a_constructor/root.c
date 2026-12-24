#include "root.strat.h"

int32_t choose(void) {
#ifdef __x86_64__
  __builtin_cpu_init();
  return __builtin_cpu_supports("avx2") ? 2 : 1;
#else
  return 1;
#endif
}

int32_t measure(void) { return 7; }
