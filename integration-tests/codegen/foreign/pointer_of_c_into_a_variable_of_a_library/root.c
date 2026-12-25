#include <netinet/in.h>

#include "root.strat.h"

static const uint8_t *const ends[] = {&in6addr_loopback.s6_addr[0], &in6addr_loopback.s6_addr[15]};

uint8_t read_end(uint64_t index) { return *ends[index % 2]; }
