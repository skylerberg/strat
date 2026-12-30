#include <stdint.h>

#include "root.strat.h"

static const uint8_t numbers[] = {5, 7};

static volatile uintptr_t tagged = (uintptr_t)numbers + ((uintptr_t)1 << 56);

bool has_tag(uint8_t tag) { return (tagged >> 56) == tag; }

uint8_t read_number(uint64_t index) {
  uintptr_t address = tagged & (((uintptr_t)1 << 56) - 1);
  return ((const uint8_t *)address)[index % 2];
}
