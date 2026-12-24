#include "root.strat.h"

#include <signal.h>
#include <sys/time.h>
#include <unistd.h>

static void succeed(int signal) {
  (void)signal;
  _exit(0);
}

bool succeed_after(int64_t milliseconds) {
  struct itimerval timer = { .it_value = { .tv_usec = milliseconds * 1000 } };
  return signal(SIGALRM, succeed) != SIG_ERR && setitimer(ITIMER_REAL, &timer, NULL) == 0;
}
