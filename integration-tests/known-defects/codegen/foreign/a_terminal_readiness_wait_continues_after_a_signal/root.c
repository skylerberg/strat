#include "root.strat.h"

#include <signal.h>
#include <sys/time.h>

static volatile sig_atomic_t alarms;

static void count_alarm(int number) {
  (void)number;
  alarms++;
}

bool start_alarms(void) {
  struct sigaction action = { .sa_handler = count_alarm };
  const struct itimerval interval = { .it_interval = { .tv_usec = 5000 }, .it_value = { .tv_usec = 5000 } };
  return sigaction(SIGALRM, &action, NULL) == 0 && setitimer(ITIMER_REAL, &interval, NULL) == 0;
}
