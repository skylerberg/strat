#ifndef STANDARD_SYSTEM_DESCRIPTORS_H
#define STANDARD_SYSTEM_DESCRIPTORS_H

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static inline int open_private_pipe(int ends[2]) {
#ifdef __APPLE__
  if (pipe(ends) != 0) return -1;
  if (fcntl(ends[0], F_SETFD, FD_CLOEXEC) == 0 && fcntl(ends[1], F_SETFD, FD_CLOEXEC) == 0) return 0;
  int error = errno;
  close(ends[0]);
  close(ends[1]);
  errno = error;
  return -1;
#else
  return pipe2(ends, O_CLOEXEC);
#endif
}

#endif
