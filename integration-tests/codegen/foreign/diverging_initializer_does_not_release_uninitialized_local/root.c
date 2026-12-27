#include "root.strat.h"
#include <stdlib.h>

struct token { int32_t id; };

static int32_t releases = 0;

token *make_token(int32_t id) {
  token *t = malloc(sizeof *t);
  if (t != NULL) t->id = id;
  return t;
}

void free_token(token *t) {
  releases++;
  free(t);
}

int32_t release_count(void) { return releases; }

void reset_releases(void) { releases = 0; }
