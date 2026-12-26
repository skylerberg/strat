#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

#include "calls.strat.h"

static int32_t error_of(int64_t result) { return result < 0 ? errno : 0; }

void release_descriptor(int32_t descriptor) { close(descriptor); }

int32_t adopt(int32_t number) { return number; }

int32_t number_of(int32_t descriptor) { return descriptor; }

int32_t close_file(int32_t descriptor) { return error_of(close(descriptor)); }

int32_t open_path(const char *path, int32_t access, int32_t creation, bool appends, int32_t *error) {
  static const int accesses[] = { O_RDONLY, O_WRONLY, O_RDWR };
  static const int creations[] = { 0, O_CREAT, O_CREAT | O_TRUNC, O_CREAT | O_EXCL };
  int flags = accesses[access] | creations[creation] | (appends ? O_APPEND : 0) | O_CLOEXEC;
  int descriptor = open(path, flags, 0666);
  *error = error_of(descriptor);
  return descriptor;
}

int32_t duplicate_descriptor(int32_t number) { return fcntl(number, F_DUPFD_CLOEXEC, 3); }

int32_t make_nonblocking(int32_t number) {
  int flags = fcntl(number, F_GETFL);
  return flags < 0 ? errno : error_of(fcntl(number, F_SETFL, flags | O_NONBLOCK));
}
