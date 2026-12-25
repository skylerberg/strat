#include "root.strat.h"

#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t alarms;
static int input[2];

static void count_alarm(int number) {
  (void)number;
  alarms++;
}

static void *write_late(void *argument) {
  const struct timespec delay = { .tv_nsec = 60000000 };
  nanosleep(&delay, NULL);
  return write(input[1], "late\n", 5) == 5 ? argument : NULL;
}

bool start_alarms(void) {
  struct sigaction action = { .sa_handler = count_alarm };
  const struct itimerval interval = { .it_interval = { .tv_usec = 5000 }, .it_value = { .tv_usec = 5000 } };
  return sigaction(SIGALRM, &action, NULL) == 0 && setitimer(ITIMER_REAL, &interval, NULL) == 0;
}

bool open_late_input(void) {
  sigset_t alarm_set, previous;
  pthread_t writer;
  if (pipe(input) != 0 || fcntl(input[0], F_SETFL, O_NONBLOCK) != 0 || dup2(input[0], 0) != 0) return false;
  sigemptyset(&alarm_set);
  sigaddset(&alarm_set, SIGALRM);
  if (pthread_sigmask(SIG_BLOCK, &alarm_set, &previous) != 0) return false;
  bool started = pthread_create(&writer, NULL, write_late, NULL) == 0 && pthread_detach(writer) == 0;
  return pthread_sigmask(SIG_SETMASK, &previous, NULL) == 0 && started;
}

int32_t count_alarms(void) { return (int32_t)alarms; }
