#include "root.strat.h"

int64_t call_with_ten(
  strat_callback_int32_int32_int32_int32_int32_int32_int32_int8_int16_int32_int64 combine, int8_t eighth, int16_t ninth, int32_t tenth
) {
  return combine.call(combine.context, 1, 1, 1, 1, 1, 1, 1, eighth, ninth, tenth);
}
