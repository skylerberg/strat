#include "root.strat.h"

uint32_t call_once(uint32_t value, strat_callback_uint32_uint32 change) {
  return change.call(change.context, value);
}
