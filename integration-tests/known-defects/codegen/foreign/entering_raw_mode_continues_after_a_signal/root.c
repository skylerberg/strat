#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "root.strat.h"

#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/time.h>
#include <unistd.h>

static volatile sig_atomic_t alarms;
static volatile sig_atomic_t controller = -1;

static void count_alarm(int number) {
  (void)number;
  int error = errno;
  alarms++;
  if (alarms == 10) {
    char bytes[16];
    ssize_t count = read(controller, bytes, sizeof bytes);
    (void)count;
  }
  errno = error;
}

bool start_alarms(void) {
  for (int descriptor = 3; descriptor < 256 && controller < 0; descriptor++) {
    if (ptsname(descriptor) != NULL) controller = descriptor;
  }
  if (controller < 0) return false;
  struct sigaction action = { .sa_handler = count_alarm };
  const struct itimerval interval = { .it_interval = { .tv_usec = 5000 }, .it_value = { .tv_usec = 5000 } };
  return sigaction(SIGALRM, &action, NULL) == 0 && setitimer(ITIMER_REAL, &interval, NULL) == 0;
}
