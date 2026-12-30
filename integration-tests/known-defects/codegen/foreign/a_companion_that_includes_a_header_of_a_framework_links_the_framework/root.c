#include "root.strat.h"

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>

bool has_main_loop(void) { return CFRunLoopGetMain() != NULL; }
#else
bool has_main_loop(void) { return true; }
#endif
