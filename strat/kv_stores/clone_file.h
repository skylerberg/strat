#ifndef CLONE_FILE_H
#define CLONE_FILE_H

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <sys/clonefile.h>
#elif defined(__linux__)
#include <linux/fs.h>
#include <sys/ioctl.h>
#endif

static inline int32_t flush_to_device(int descriptor) {
#if defined(__APPLE__)
  if (fcntl(descriptor, F_FULLFSYNC) == 0) return 0;
#endif
  return fsync(descriptor) == 0 ? 0 : errno;
}

static inline int32_t copy_contents(int source, int target) {
  uint8_t buffer[1 << 15];
  off_t offset = 0;
  for (;;) {
    ssize_t count = pread(source, buffer, sizeof buffer, offset);
    if (count < 0 && errno == EINTR) continue;
    if (count < 0) return errno;
    if (count == 0) return 0;
    for (ssize_t written = 0; written < count;) {
      ssize_t step = pwrite(target, buffer + written, (size_t)(count - written), offset + written);
      if (step < 0 && errno == EINTR) continue;
      if (step < 0) return errno;
      written += step;
    }
    offset += count;
  }
}

static inline int32_t clone_file(int source, const char *path) {
#if defined(__APPLE__)
  if (fclonefileat(source, AT_FDCWD, path, 0) == 0) return 0;
  if (errno != ENOTSUP && errno != EXDEV) return errno;
#endif
  int target = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
  if (target < 0) return errno;
  int32_t error = 0;
#if defined(__linux__)
  if (ioctl(target, FICLONE, source) != 0) error = copy_contents(source, target);
#else
  error = copy_contents(source, target);
#endif
  if (error == 0) error = flush_to_device(target);
  close(target);
  if (error != 0) unlink(path);
  return error;
}

#endif
