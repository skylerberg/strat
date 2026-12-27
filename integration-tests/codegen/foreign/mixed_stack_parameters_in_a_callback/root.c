#include "root.strat.h"

int64_t call_mixed(
  strat_callback_int64_int64_int64_int64_int64_int64_int64_int64_float64_float64_float64_float64_float64_float64_float64_float64_float32_uint8_float64_int16_bool_float32_int8_int64 combine,
  float s0, uint8_t s1, double s2, int16_t s3, bool s4, float s5, int8_t s6
) {
  return combine.call(
    combine.context,
    1, 2, 3, 4, 5, 6, 7, 8,
    0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5,
    s0, s1, s2, s3, s4, s5, s6
  );
}
