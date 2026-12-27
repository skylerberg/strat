#include "file_pages.strat.h"

#include "clone_file.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <time.h>
#include <unistd.h>

struct page_file {
  int descriptor;
  void *mapping;
  size_t mapped;
  size_t extent;
  unsigned reads_before_mapping;
};

static void unmap_pages(struct page_file *file) {
  if (file->mapped != 0) munmap(file->mapping, file->mapped);
  file->mapped = 0;
  file->mapping = NULL;
}

void close_page_file(struct page_file *file) {
  unmap_pages(file);
  close(file->descriptor);
  free(file);
}

struct page_file *open_descriptor(strat_uint8_list path, bool is_read_only, int32_t *error) {
  int flags = O_CLOEXEC | (is_read_only ? O_RDONLY : O_RDWR | O_CREAT);
  int descriptor;
  do descriptor = open((const char *)path.data, flags, 0644);
  while (descriptor < 0 && errno == EINTR);
  if (descriptor < 0) {
    *error = errno;
    return NULL;
  }
  struct page_file *file = calloc(1, sizeof(*file));
  if (file == NULL) {
    *error = ENOMEM;
    close(descriptor);
    return NULL;
  }
  file->descriptor = descriptor;
  file->reads_before_mapping = 16;
  return file;
}

static bool mapped_range(struct page_file *file, uint64_t end) {
  if (end > file->extent) return false;
  if (file->reads_before_mapping != 0) {
    file->reads_before_mapping--;
    return false;
  }
  if (end <= file->mapped) return true;
  void *mapping = mmap(NULL, file->extent, PROT_READ, MAP_SHARED, file->descriptor, 0);
  if (mapping == MAP_FAILED) {
    file->extent = 0;
    return false;
  }
  unmap_pages(file);
  file->mapping = mapping;
  file->mapped = file->extent;
  return true;
}

int32_t read_block(struct page_file *file, uint64_t offset, strat_uint8_buffer *block, uint64_t limit) {
  if (offset > INT64_MAX || limit > INT64_MAX - offset) return EOVERFLOW;
  if (mapped_range(file, offset + limit)) {
    memcpy(block->data, (const uint8_t *)file->mapping + offset, limit);
    block->length = limit;
    return 0;
  }
  uint64_t length = 0;
  while (length < limit) {
    ssize_t count = pread(file->descriptor, block->data + length, limit - length, (off_t)(offset + length));
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) return errno;
    if (count == 0) break;
    length += (uint64_t)count;
  }
  block->length = length;
  return 0;
}

int32_t write_block(struct page_file *file, uint64_t offset, strat_uint8_list bytes) {
  if (offset > INT64_MAX || bytes.length > INT64_MAX - offset) return EOVERFLOW;
  uint64_t length = 0;
  while (length < bytes.length) {
    ssize_t count = pwrite(file->descriptor, bytes.data + length, bytes.length - length, (off_t)(offset + length));
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) return errno;
    if (count == 0) return EIO;
    length += (uint64_t)count;
  }
  return 0;
}

int32_t flush_descriptor(struct page_file *file) { return flush_to_device(file->descriptor); }

static int64_t now_in_milliseconds(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

int32_t acquire_lock(struct page_file *file, bool is_exclusive, uint32_t timeout_ms) {
  int64_t deadline = now_in_milliseconds() + timeout_ms;
  long wait_ns = 50000;
  while (flock(file->descriptor, (is_exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0) {
    if (errno != EWOULDBLOCK && errno != EINTR) return errno;
    if (now_in_milliseconds() >= deadline) return EWOULDBLOCK;
    nanosleep(&(struct timespec){ .tv_nsec = wait_ns }, NULL);
    if (wait_ns < 5000000) wait_ns *= 2;
  }
  if (is_exclusive) return 0;
  struct stat metadata;
  if (fstat(file->descriptor, &metadata) != 0) {
    int error = errno;
    flock(file->descriptor, LOCK_UN);
    return error;
  }
  file->extent = S_ISREG(metadata.st_mode) && metadata.st_size > 0 ? (size_t)metadata.st_size : 0;
  if (file->extent < file->mapped) unmap_pages(file);
  return 0;
}

void release_lock(struct page_file *file) {
  file->extent = 0;
  flock(file->descriptor, LOCK_UN);
}

int32_t clone_descriptor(struct page_file *source, strat_uint8_list destination) {
  return clone_file(source->descriptor, (const char *)destination.data);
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
