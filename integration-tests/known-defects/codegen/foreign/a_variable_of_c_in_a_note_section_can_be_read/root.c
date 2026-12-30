#include "root.strat.h"

#ifdef __linux__
__attribute__((section(".note.version")))
#endif
static const int32_t versions[3] = {5, 7, 11};

int32_t read_version(int32_t index) { return versions[index]; }
