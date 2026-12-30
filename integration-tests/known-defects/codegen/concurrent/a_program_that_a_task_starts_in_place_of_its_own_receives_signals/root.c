#include "root.strat.h"

#include <pthread.h>
#include <signal.h>
#include <stddef.h>

bool receives_termination(void) {
  sigset_t blocked;
  return pthread_sigmask(SIG_BLOCK, NULL, &blocked) == 0 && sigismember(&blocked, SIGTERM) == 0;
}
