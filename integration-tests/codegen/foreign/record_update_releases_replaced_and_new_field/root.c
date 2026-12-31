#include "root.strat.h"
#include <stdlib.h>

struct token { int32_t id; };

static int32_t releases = 0;
static int32_t release_sum_value = 0;

token *make_token(int32_t id) {
  token *t = malloc(sizeof *t);
  if (t != NULL) t->id = id;
  return t;
}

void free_token(token *t) {
  releases++;
  release_sum_value += t->id;
  free(t);
}

int32_t release_count(void) { return releases; }

int32_t release_sum(void) { return release_sum_value; }

void reset_releases(void) {
  releases = 0;
  release_sum_value = 0;
}
