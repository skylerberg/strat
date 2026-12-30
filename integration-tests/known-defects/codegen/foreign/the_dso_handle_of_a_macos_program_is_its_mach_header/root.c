#include "root.strat.h"

#ifdef __APPLE__
#include <mach-o/loader.h>

extern const struct mach_header_64 __dso_handle;

bool starts_with_header(void) { return __dso_handle.magic == MH_MAGIC_64; }
#else
bool starts_with_header(void) { return true; }
#endif
