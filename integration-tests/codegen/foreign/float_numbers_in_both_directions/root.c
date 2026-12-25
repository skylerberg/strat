#include "root.strat.h"

double combine(float a, double b, int32_t c, double d, double e, double f, double g, double h, double i, double j, float k, double *sum) {
  *sum = a + b + c + d + e + f + g + h + i + j + k;
  return a * 2.0 - k;
}

float apply(strat_callback_float32_float64_float32 measure, float first, double second) {
  return measure.call(measure.context, first, second) + 1.0f;
}

double total(strat_float64_list numbers) {
  double sum = 0;
  for (uint64_t index = 0; index < numbers.length; index++) sum += numbers.data[index];
  return sum;
}
