#include "root.strat.h"

uint64_t count_byte(strat_uint8_list bytes, uint8_t byte) {
  uint64_t count = 0;
  for (uint64_t index = 0; index < bytes.length; index++) {
    if (bytes.data[index] == byte) count++;
  }
  return count;
}

void double_all(strat_int32_buffer *numbers, uint64_t *count) {
  for (uint64_t index = 0; index < numbers->length; index++) numbers->data[index] *= 2;
  *count = numbers->length;
}

bool is_even(int64_t number) { return number % 2 == 0; }

double never_called(strat_float64_list numbers) { return numbers.length > 0 ? numbers.data[0] : 0; }
