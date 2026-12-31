#include "root.strat.h"

#ifdef __GLIBC__
#include <link.h>

int32_t read_version(void) { return _r_debug.r_version; }
#elif defined(__linux__)
extern char **environ;

int32_t read_version(void) { return environ != 0; }
#else
int32_t read_version(void) { return 1; }
#endif
