#include "root.strat.h"

uint64_t count_byte(strat_uint8_list bytes, uint8_t byte) {
  uint64_t count = 0;
  for (uint64_t index = 0; index < bytes.length; index++) {
    if (bytes.data[index] == byte) count++;
  }
  return count;
}
