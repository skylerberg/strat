#include "root.strat.h"

#include <stdbool.h>

#ifdef __APPLE__
extern char object_class[] __asm__("_OBJC_CLASS_$_NSObject");
const void *objc_getClass(const char *name);
bool finds_the_class_by_its_symbol(void) { return objc_getClass("NSObject") == (const void *)object_class; }
#else
bool finds_the_class_by_its_symbol(void) { return true; }
#endif
