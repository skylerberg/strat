#include "random.strat.h"

#include <unistd.h>
#ifdef __APPLE__
#include <sys/random.h>
#endif

bool draw_word(uint64_t *word) { return getentropy(word, sizeof *word) == 0; }
