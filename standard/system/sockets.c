#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

#include "sockets.strat.h"

struct address_list {
  struct addrinfo *first, *next;
};

static int32_t error_of(int64_t result) { return result < 0 ? errno : 0; }

static socklen_t encode_address(strat_uint8_list octets, uint16_t port, struct sockaddr_storage *encoded) {
  memset(encoded, 0, sizeof *encoded);
  if (octets.length == sizeof(struct in_addr)) {
    struct sockaddr_in *address = (struct sockaddr_in *)encoded;
    address->sin_family = AF_INET;
    address->sin_port = htons(port);
    memcpy(&address->sin_addr, octets.data, sizeof address->sin_addr);
    return sizeof *address;
  }
  struct sockaddr_in6 *address = (struct sockaddr_in6 *)encoded;
  address->sin6_family = AF_INET6;
  address->sin6_port = htons(port);
  memcpy(&address->sin6_addr, octets.data, sizeof address->sin6_addr);
  return sizeof *address;
}

static void decode_address(const struct sockaddr *encoded, strat_uint8_buffer *octets, uint16_t *port) {
  octets->length = 0;
  *port = 0;
  if (encoded->sa_family == AF_INET) {
    const struct sockaddr_in *address = (const struct sockaddr_in *)encoded;
    memcpy(octets->data, &address->sin_addr, sizeof address->sin_addr);
    octets->length = sizeof address->sin_addr;
    *port = ntohs(address->sin_port);
  } else if (encoded->sa_family == AF_INET6) {
    const struct sockaddr_in6 *address = (const struct sockaddr_in6 *)encoded;
    memcpy(octets->data, &address->sin6_addr, sizeof address->sin6_addr);
    octets->length = sizeof address->sin6_addr;
    *port = ntohs(address->sin6_port);
  }
}

static int32_t encode_path(strat_uint8_list path, struct sockaddr_un *encoded) {
  memset(encoded, 0, sizeof *encoded);
  if (path.length == 0 || path.length >= sizeof encoded->sun_path) return EINVAL;
  if (memchr(path.data, 0, path.length) != NULL) return EINVAL;
  encoded->sun_family = AF_UNIX;
  memcpy(encoded->sun_path, path.data, path.length);
  return 0;
}

#ifdef __APPLE__

static int prepare_socket(int descriptor, int32_t *error) {
  *error = error_of(descriptor);
  if (descriptor < 0) return -1;
  fcntl(descriptor, F_SETFD, FD_CLOEXEC);
  int flags = fcntl(descriptor, F_GETFL);
  if (flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0) return descriptor;
  *error = errno;
  close(descriptor);
  return -1;
}

static int create_socket(int family, int type, int32_t *error) { return prepare_socket(socket(family, type, 0), error); }

static int accept_socket(int listener, struct sockaddr *address, socklen_t *length, int32_t *error) {
  return prepare_socket(accept(listener, address, length), error);
}

#else

static int create_socket(int family, int type, int32_t *error) {
  int descriptor = socket(family, type | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
  *error = error_of(descriptor);
  return descriptor;
}

static int accept_socket(int listener, struct sockaddr *address, socklen_t *length, int32_t *error) {
  int descriptor = accept4(listener, address, length, SOCK_CLOEXEC | SOCK_NONBLOCK);
  *error = error_of(descriptor);
  return descriptor;
}

#endif

int32_t open_socket(int32_t family, bool is_datagram, int32_t *error) {
  static const int families[] = { AF_UNIX, AF_INET, AF_INET6 };
  return create_socket(families[family], is_datagram ? SOCK_DGRAM : SOCK_STREAM, error);
}

int32_t bind_socket(int32_t descriptor, strat_uint8_list octets, uint16_t port) {
  struct sockaddr_storage address;
  socklen_t length = encode_address(octets, port, &address);
  int enabled = 1, disabled = 0;
  if (setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, sizeof enabled) != 0) return errno;
  if (address.ss_family == AF_INET6) setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &disabled, sizeof disabled);
  return error_of(bind(descriptor, (struct sockaddr *)&address, length));
}

int32_t bind_path(int32_t descriptor, strat_uint8_list path) {
  struct sockaddr_un address;
  int32_t error = encode_path(path, &address);
  return error != 0 ? error : error_of(bind(descriptor, (struct sockaddr *)&address, sizeof address));
}

int32_t start_listening(int32_t descriptor) { return error_of(listen(descriptor, 1024)); }

int32_t connect_socket(int32_t descriptor, strat_uint8_list octets, uint16_t port) {
  struct sockaddr_storage address;
  socklen_t length = encode_address(octets, port, &address);
  return error_of(connect(descriptor, (struct sockaddr *)&address, length));
}

int32_t connect_path(int32_t descriptor, strat_uint8_list path) {
  struct sockaddr_un address;
  int32_t error = encode_path(path, &address);
  return error != 0 ? error : error_of(connect(descriptor, (struct sockaddr *)&address, sizeof address));
}

int32_t read_connect_error(int32_t descriptor) {
  int error = 0;
  socklen_t length = sizeof error;
  return getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0 ? error : errno;
}

int32_t accept_connection(int32_t listener, strat_uint8_buffer *octets, uint16_t *port, int32_t *error) {
  struct sockaddr_storage address;
  memset(&address, 0, sizeof address);
  socklen_t length = sizeof address;
  int descriptor = accept_socket(listener, (struct sockaddr *)&address, &length, error);
  if (descriptor >= 0) decode_address((struct sockaddr *)&address, octets, port);
  return descriptor;
}

int32_t read_local_address(int32_t descriptor, strat_uint8_buffer *octets, uint16_t *port) {
  struct sockaddr_storage address;
  socklen_t length = sizeof address;
  if (getsockname(descriptor, (struct sockaddr *)&address, &length) != 0) return errno;
  decode_address((struct sockaddr *)&address, octets, port);
  return 0;
}

static int32_t change_option(int32_t descriptor, int level, int option, int value) {
  return error_of(setsockopt(descriptor, level, option, &value, sizeof value));
}

int32_t change_no_delay(int32_t descriptor, bool is_enabled) {
  return change_option(descriptor, IPPROTO_TCP, TCP_NODELAY, is_enabled);
}

int32_t change_keep_alive(int32_t descriptor, int32_t idle_seconds) {
#ifdef __APPLE__
  int idle_option = TCP_KEEPALIVE;
#else
  int idle_option = TCP_KEEPIDLE;
#endif
  int32_t error = change_option(descriptor, SOL_SOCKET, SO_KEEPALIVE, idle_seconds > 0);
  return error != 0 || idle_seconds <= 0 ? error : change_option(descriptor, IPPROTO_TCP, idle_option, idle_seconds);
}

int32_t shut_socket(int32_t descriptor, bool receiving, bool sending) {
  return error_of(shutdown(descriptor, receiving && sending ? SHUT_RDWR : receiving ? SHUT_RD : SHUT_WR));
}

int32_t change_timeout(int32_t descriptor, bool receiving, bool sending, int64_t microseconds) {
  struct timeval timeout = { .tv_sec = microseconds / 1000000, .tv_usec = (suseconds_t)(microseconds % 1000000) };
  if (receiving && setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout) != 0) return errno;
  if (sending && setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout) != 0) return errno;
  return 0;
}

int32_t send_datagram(int32_t descriptor, strat_uint8_list bytes, strat_uint8_list octets, uint16_t port, uint64_t *sent) {
  struct sockaddr_storage address;
  socklen_t length = encode_address(octets, port, &address);
  ssize_t count = sendto(descriptor, bytes.data, bytes.length, 0, (struct sockaddr *)&address, length);
  *sent = count < 0 ? 0 : (uint64_t)count;
  return error_of(count);
}

int32_t receive_datagram(int32_t descriptor, strat_uint8_buffer *buffer, uint64_t limit, strat_uint8_buffer *octets,
                         uint16_t *port) {
  struct sockaddr_storage address;
  memset(&address, 0, sizeof address);
  socklen_t length = sizeof address;
  ssize_t count = recvfrom(descriptor, buffer->data + buffer->length, limit, 0, (struct sockaddr *)&address, &length);
  if (count < 0) return errno;
  buffer->length += (uint64_t)count;
  decode_address((struct sockaddr *)&address, octets, port);
  return 0;
}

void free_addresses(address_list *addresses) {
  freeaddrinfo(addresses->first);
  free(addresses);
}

address_list *resolve_host(const char *name, int32_t *failure) {
  struct addrinfo hints = { .ai_socktype = SOCK_STREAM }, *first = NULL;
  int error = getaddrinfo(name, NULL, &hints, &first);
  bool is_unknown = error == EAI_NONAME;
#ifdef EAI_NODATA
  is_unknown = is_unknown || error == EAI_NODATA;
#endif
  *failure = is_unknown ? 1 : 2;
  if (error != 0) return NULL;
  address_list *addresses = malloc(sizeof *addresses);
  if (addresses == NULL) abort();
  *addresses = (address_list){ .first = first, .next = first };
  return addresses;
}

bool next_address(address_list *addresses, strat_uint8_buffer *octets) {
  if (addresses->next == NULL) return false;
  uint16_t port;
  decode_address(addresses->next->ai_addr, octets, &port);
  addresses->next = addresses->next->ai_next;
  return true;
}
