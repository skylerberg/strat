#include "root.strat.h"

int64_t check_stacked(
  int64_t r0, int64_t r1, int64_t r2, int64_t r3, int64_t r4, int64_t r5, int64_t r6, int64_t r7,
  double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7,
  bool s0, uint8_t s1, int8_t s2, uint16_t s3, int16_t s4, uint32_t s5, int32_t s6, float s7, double s8
) {
  int ints = r0 == 1 && r1 == 2 && r2 == 3 && r3 == 4 && r4 == 5 && r5 == 6 && r6 == 7 && r7 == 8;
  int floats = d0 == 0.5 && d1 == 1.5 && d2 == 2.5 && d3 == 3.5 && d4 == 4.5 && d5 == 5.5 && d6 == 6.5 && d7 == 7.5;
  int stack = s0 && s1 == 250 && s2 == -100 && s3 == 65000 && s4 == -30000
    && s5 == 4000000000u && s6 == -2000000000 && s7 == 1.25f && s8 == 9.5;
  return (ints && floats && stack) ? 1 : 0;
}
