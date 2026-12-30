#include <stdlib.h>

#include "root.strat.h"

div_t *divide(int32_t dividend, int32_t divisor) {
  div_t *division = malloc(sizeof *division);
  if (division != NULL) *division = div(dividend, divisor);
  return division;
}

int32_t read_quotient(div_t *division) { return division->quot; }

void free_division(div_t *division) { free(division); }
