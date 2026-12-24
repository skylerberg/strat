#include <pthread.h>

#include "root.strat.h"

bool is_this_thread(void) { return pthread_equal(pthread_self(), pthread_self()) != 0; }
