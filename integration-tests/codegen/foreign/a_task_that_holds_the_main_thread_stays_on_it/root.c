#include "root.strat.h"

#include <pthread.h>

uint64_t current_thread(void) { return (uint64_t)(uintptr_t)pthread_self(); }
