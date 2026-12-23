#include "signals.strat.h"

#include <signal.h>
#include <time.h>

bool receive_blocked(int32_t number) {
  sigset_t pending, awaited;
  if (sigpending(&pending) != 0 || sigismember(&pending, number) != 1) return false;
  sigemptyset(&awaited);
  sigaddset(&awaited, number);
#ifdef __linux__
  struct timespec immediately = { 0 };
  return sigtimedwait(&awaited, NULL, &immediately) == number;
#else
  int received = 0;
  return sigwait(&awaited, &received) == 0 && received == number;
#endif
}
