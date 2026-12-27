#include <math.h>
#include "root.strat.h"

double make_special(int32_t kind) {
  if (kind == 0) return INFINITY;
  if (kind == 1) return -INFINITY;
  if (kind == 2) return -0.0;
  return NAN;
}

bool check_special(double value, int32_t kind) {
  if (kind == 0) return isinf(value) && !signbit(value);
  if (kind == 1) return isinf(value) && signbit(value);
  if (kind == 2) return value == 0.0 && signbit(value);
  return isnan(value);
}

float make_special_f32(int32_t kind) {
  if (kind == 0) return INFINITY;
  if (kind == 1) return -INFINITY;
  if (kind == 2) return -0.0f;
  return NAN;
}

bool check_special_f32(float value, int32_t kind) {
  if (kind == 0) return isinf(value) && !signbit(value);
  if (kind == 1) return isinf(value) && signbit(value);
  if (kind == 2) return value == 0.0f && signbit(value);
  return isnan(value);
}
