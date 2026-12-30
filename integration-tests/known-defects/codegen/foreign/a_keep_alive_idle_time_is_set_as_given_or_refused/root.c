#define _GNU_SOURCE
#include "root.strat.h"

#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>

#ifdef __APPLE__
#define IDLE_OPTION TCP_KEEPALIVE
#else
#define IDLE_OPTION TCP_KEEPIDLE
#endif

int32_t keep_alive_idle_seconds(void) {
  for (int descriptor = 3; descriptor < 1024; descriptor++) {
    int enabled = 0;
    socklen_t length = sizeof enabled;
    if (getsockopt(descriptor, SOL_SOCKET, SO_KEEPALIVE, &enabled, &length) < 0 || enabled == 0) continue;
    int idle = 0;
    length = sizeof idle;
    if (getsockopt(descriptor, IPPROTO_TCP, IDLE_OPTION, &idle, &length) == 0) return idle;
  }
  return -1;
}
