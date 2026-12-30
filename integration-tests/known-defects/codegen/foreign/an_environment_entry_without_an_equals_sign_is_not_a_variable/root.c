#include "root.strat.h"

extern char **environ;

static char *entries[] = { "STRAT_STRAY", "STRAT_KEPT=1", 0 };

void replace_environment(void) {
  environ = entries;
}
