#include "root.strat.h"

static const char name[] = "été";

uint8_t read_byte(uint64_t index) { return (uint8_t)name[index % sizeof name]; }
