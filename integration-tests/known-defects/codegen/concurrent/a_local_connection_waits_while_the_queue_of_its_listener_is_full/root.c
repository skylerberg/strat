#include "root.strat.h"

#include <sys/socket.h>

void limit_listeners_to_one_waiting_connection(void) {
  for (int descriptor = 3; descriptor < 256; descriptor++) {
    int is_listening = 0;
    socklen_t size = sizeof is_listening;
    if (getsockopt(descriptor, SOL_SOCKET, SO_ACCEPTCONN, &is_listening, &size) == 0 && is_listening) {
      listen(descriptor, 0);
    }
  }
}
