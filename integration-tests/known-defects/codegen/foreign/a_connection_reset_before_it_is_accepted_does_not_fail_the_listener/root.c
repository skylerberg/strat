#include "root.strat.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

bool connect_and_reset(uint16_t port) {
  int descriptor = socket(AF_INET, SOCK_STREAM, 0);
  if (descriptor < 0) return false;
  struct sockaddr_in address;
  memset(&address, 0, sizeof address);
  address.sin_family = AF_INET;
  address.sin_port = htons(port);
  address.sin_addr.s_addr = htonl(0x7f000001);
  bool is_connected = connect(descriptor, (struct sockaddr *)&address, sizeof address) == 0;
  struct linger reset = {1, 0};
  bool is_configured = setsockopt(descriptor, SOL_SOCKET, SO_LINGER, &reset, sizeof reset) == 0;
  return close(descriptor) == 0 && is_connected && is_configured;
}
