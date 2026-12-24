#include "platform.strat.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <sys/clonefile.h>
#elif defined(__linux__)
#include <linux/fs.h>
#include <sys/ioctl.h>
#endif

static int32_t copy_file_contents(const char *source_path, const char *destination_path) {
  int source_fd = open(source_path, O_RDONLY | O_CLOEXEC);
  if (source_fd < 0) return errno;

  int destination_fd = open(destination_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
  if (destination_fd < 0) {
    int err = errno;
    close(source_fd);
    return err;
  }

  int32_t result = 0;
#if defined(__linux__) && defined(FICLONE)
  if (ioctl(destination_fd, FICLONE, source_fd) == 0) {
    if (fsync(destination_fd) != 0) result = errno;
    close(destination_fd);
    close(source_fd);
    if (result != 0) unlink(destination_path);
    return result;
  }
#endif

  uint8_t buffer[65536];
  for (;;) {
    ssize_t count = read(source_fd, buffer, sizeof(buffer));
    if (count < 0) {
      if (errno == EINTR) continue;
      result = errno;
      break;
    }
    if (count == 0) break;
    ssize_t written = 0;
    while (written < count) {
      ssize_t step = write(destination_fd, buffer + written, (size_t)(count - written));
      if (step < 0) {
        if (errno == EINTR) continue;
        result = errno;
        break;
      }
      written += step;
    }
    if (result != 0) break;
  }

  if (result == 0 && fsync(destination_fd) != 0) result = errno;
  close(destination_fd);
  close(source_fd);
  if (result != 0) unlink(destination_path);
  return result;
}

int32_t kv_open_lock(strat_uint8_list path, bool read_only, int32_t *err_code) {
  int flags = (read_only ? O_RDONLY : (O_RDWR | O_CREAT)) | O_CLOEXEC;
  int descriptor;
  do {
    descriptor = open((const char *)path.data, flags, 0644);
  } while (descriptor < 0 && errno == EINTR);
  if (descriptor < 0) {
    *err_code = errno;
    return -1;
  }
  *err_code = 0;
  return descriptor;
}

int32_t kv_flock(int32_t descriptor, int32_t mode) {
  int op = LOCK_UN;
  if (mode == 1) op = LOCK_SH;
  else if (mode == 2) op = LOCK_EX;
  while (flock(descriptor, op) != 0) {
    if (errno == EINTR) continue;
    return errno;
  }
  return 0;
}

int32_t kv_close_lock(int32_t descriptor) {
  while (close(descriptor) != 0) {
    if (errno == EINTR) continue;
    return errno;
  }
  return 0;
}

int32_t kv_clone_file(strat_uint8_list source_path, strat_uint8_list destination_path) {
  const char *source = (const char *)source_path.data;
  const char *destination = (const char *)destination_path.data;
#if defined(__APPLE__)
  if (clonefile(source, destination, 0) == 0) {
    return 0;
  }
  if (errno == EEXIST) {
    return EEXIST;
  }
  if (errno == ENOENT) {
    return ENOENT;
  }
#endif
  return copy_file_contents(source, destination);
}
