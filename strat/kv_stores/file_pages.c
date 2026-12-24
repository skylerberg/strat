#include "file_pages.strat.h"

#include "clone_file.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <time.h>
#include <unistd.h>

int32_t open_descriptor(strat_uint8_list path, bool is_read_only, int32_t *error) {
  int flags = O_CLOEXEC | (is_read_only ? O_RDONLY : O_RDWR | O_CREAT);
  int descriptor;
  do descriptor = open((const char *)path.data, flags, 0644);
  while (descriptor < 0 && errno == EINTR);
  *error = descriptor < 0 ? errno : 0;
  return descriptor;
}

int32_t read_block(int32_t descriptor, uint64_t offset, strat_uint8_buffer *block, uint64_t limit) {
  uint64_t length = 0;
  while (length < limit) {
    ssize_t count = pread(descriptor, block->data + length, limit - length, (off_t)(offset + length));
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) return errno;
    if (count == 0) break;
    length += (uint64_t)count;
  }
  block->length = length;
  return 0;
}

int32_t write_block(int32_t descriptor, uint64_t offset, strat_uint8_list bytes) {
  uint64_t length = 0;
  while (length < bytes.length) {
    ssize_t count = pwrite(descriptor, bytes.data + length, bytes.length - length, (off_t)(offset + length));
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) return errno;
    length += (uint64_t)count;
  }
  return 0;
}

int32_t flush_descriptor(int32_t descriptor) { return flush_to_device(descriptor); }

static int64_t now_in_milliseconds(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

int32_t acquire_lock(int32_t descriptor, bool is_exclusive, uint32_t timeout_ms) {
  int64_t deadline = now_in_milliseconds() + timeout_ms;
  long wait_ns = 50000;
  while (flock(descriptor, (is_exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0) {
    if (errno != EWOULDBLOCK && errno != EINTR) return errno;
    if (now_in_milliseconds() >= deadline) return EWOULDBLOCK;
    nanosleep(&(struct timespec){ .tv_nsec = wait_ns }, NULL);
    if (wait_ns < 5000000) wait_ns *= 2;
  }
  return 0;
}

void release_lock(int32_t descriptor) { flock(descriptor, LOCK_UN); }

int32_t clone_descriptor(int32_t source, strat_uint8_list destination) {
  return clone_file(source, (const char *)destination.data);
}

int32_t classify_error(int32_t number) {
  switch (number) {
    case ENOENT: return 1;
    case EEXIST: return 2;
    case EWOULDBLOCK: return 3;
    default: return 0;
  }
}

uint64_t describe_error(int32_t number, strat_uint8_buffer *output) {
  const char *message = strerror(number);
  uint64_t length = strlen(message);
  if (length > output->capacity) length = output->capacity;
  memcpy(output->data, message, length);
  output->length = length;
  return length;
}
