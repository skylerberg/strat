#include "root.strat.h"

#include <stdbool.h>

#ifdef __APPLE__
const void *CFRunLoopGetMain(void);
bool has_system_services(void) { return CFRunLoopGetMain() != 0; }
#else
bool has_system_services(void) { return true; }
#endif
