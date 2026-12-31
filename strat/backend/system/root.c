#include "root.strat.h"
#ifdef __linux__
#include <features.h>
#endif

bool strat_host_uses_musl(void) {
#if defined(__linux__) && !defined(__GLIBC__)
  return true;
#else
  return false;
#endif
}
