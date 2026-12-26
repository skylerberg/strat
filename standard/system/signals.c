#include "signals.strat.h"

#include <signal.h>
#include <stddef.h>

void deliver_blocked(int32_t number) {
  sigset_t awaited, previous;
  sigemptyset(&awaited);
  sigaddset(&awaited, number);
  pthread_sigmask(SIG_UNBLOCK, &awaited, &previous);
  pthread_sigmask(SIG_SETMASK, &previous, NULL);
}
