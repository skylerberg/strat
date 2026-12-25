#include "root.strat.h"

#define CALL(result, callback, number) (((result (*)(void *, uint32_t))(callback).call)((callback).context, (uint32_t)(number)))

bool are_extended(
  strat_callback_int8_int8 int8, strat_callback_int16_int16 int16, strat_callback_uint8_uint8 uint8,
  strat_callback_uint16_uint16 uint16, strat_callback_bool_bool negate
) {
  return CALL(int32_t, int8, 100) == -56 && CALL(int32_t, int16, 20000) == -25536 && CALL(uint32_t, uint8, 200) == 144
    && CALL(uint32_t, uint16, 40000) == 14464 && CALL(uint32_t, negate, 0) == 1 && CALL(uint32_t, negate, 1) == 0;
}

bool are_truncated(strat_callback_uint8_bool is_four, strat_callback_int16_bool is_negative) {
  return CALL(uint32_t, is_four, 0x304) == 1 && CALL(uint32_t, is_negative, 0x18000) == 1 && CALL(uint32_t, is_negative, 0x80001) == 0;
}

int64_t apply(strat_callback_int16_int16 measure, int16_t number) { return measure.call(measure.context, number); }
