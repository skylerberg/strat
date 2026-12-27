#include "root.strat.h"

uint64_t check_empty_bytes(strat_uint8_list bytes) { return bytes.length; }

uint64_t check_empty_floats(strat_float64_list numbers) { return numbers.length; }

uint64_t check_empty_buffer(strat_int32_buffer *numbers) { return numbers->length; }
