#include "root.strat.h"

__attribute__((weak)) int32_t scale(void) { return 10; }

#ifdef __linux__
static int32_t own_scale(void) __attribute__((alias("scale")));
#else
static int32_t own_scale(void) { return 10; }
#endif

int32_t read_linked(void) { return scale(); }

int32_t read_own(void) { return own_scale(); }
