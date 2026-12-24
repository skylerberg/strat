#include "root.strat.h"

int64_t widen_int8(int8_t number) { return number; }
int64_t widen_int16(int16_t number) { return number; }
int64_t widen_uint8(uint8_t number) { return number; }
int64_t widen_uint16(uint16_t number) { return number; }
int8_t negate_int8(int8_t number) { return (int8_t)-number; }

int64_t sum_all(
  int8_t a, int8_t b, int8_t c, int8_t d, int8_t e, int8_t f, int8_t g, int8_t h, int8_t i, int16_t j, uint8_t k, bool l
) {
  return a + b + c + d + e + f + g + h + i * 10 + j * 1000 + k * 100000 + (l ? 100000000 : 0);
}
