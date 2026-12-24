#include "root.strat.h"
#include <string.h>

bool is_same_text(const char *terminated, strat_uint8_list bytes) {
  return strlen(terminated) == bytes.length && memcmp(terminated, bytes.data, bytes.length) == 0;
}
