#include "root.strat.h"

double keep_across(strat_callback_float64_float64 callback, double seed) {
  double a = seed * 1.5;
  double b = seed * 2.5;
  double c = seed * 3.5;
  double d = seed * 4.5;
  double e = seed * 5.5;
  double f = seed * 6.5;
  double g = seed * 7.5;
  double h = seed * 8.5;
  double r = callback.call(callback.context, seed);
  return a + 2.0 * b + 3.0 * c + 4.0 * d + 5.0 * e + 6.0 * f + 7.0 * g + 8.0 * h + r;
}
