#include "root.strat.h"

#ifdef __linux__
#include <link.h>

int32_t read_version(void) { return _r_debug.r_version; }
#else
int32_t read_version(void) { return 1; }
#endif
