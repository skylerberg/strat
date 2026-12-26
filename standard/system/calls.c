#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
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

void free_status(struct stat *status) { free(status); }

static struct stat *owned_status(int outcome, struct stat *status, int32_t *error) {
  *error = error_of(outcome);
  if (outcome == 0) return status;
  free(status);
  return NULL;
}

struct stat *describe_descriptor(int32_t number, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status == NULL) abort();
  return owned_status(fstat(number, status), status, error);
}

struct stat *describe_path(const char *path, bool follows_links, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status == NULL) abort();
  return owned_status(follows_links ? stat(path, status) : lstat(path, status), status, error);
}

int32_t read_kind(struct stat *status) {
  return S_ISREG(status->st_mode) ? 0 : S_ISDIR(status->st_mode) ? 1 : S_ISLNK(status->st_mode) ? 2 : 3;
}

uint64_t read_device(struct stat *status) { return (uint64_t)status->st_dev; }

uint64_t read_inode(struct stat *status) { return (uint64_t)status->st_ino; }

uint64_t read_length(struct stat *status) { return (uint64_t)status->st_size; }

uint32_t read_mode(struct stat *status) { return status->st_mode & 07777; }

bool read_time(struct stat *status, int32_t moment, int64_t *seconds, int64_t *nanoseconds) {
#ifdef __APPLE__
  struct timespec moments[] = { status->st_mtimespec, status->st_atimespec, status->st_ctimespec, status->st_birthtimespec };
#else
  struct timespec moments[] = { status->st_mtim, status->st_atim, status->st_ctim };
#endif
  if ((size_t)moment >= sizeof moments / sizeof *moments) return false;
  *seconds = moments[moment].tv_sec;
  *nanoseconds = moments[moment].tv_nsec;
  return true;
}

void keep_ended_children(void) {
  struct sigaction current;
  if (sigaction(SIGCHLD, NULL, &current) == 0 && current.sa_handler == SIG_IGN) signal(SIGCHLD, SIG_DFL);
}

int32_t await_process(int32_t process, uint8_t *code, int32_t *ending_signal) {
  int status;
  if (waitpid(process, &status, 0) < 0) return errno;
  *code = WIFEXITED(status) ? (uint8_t)WEXITSTATUS(status) : 0;
  *ending_signal = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
  return 0;
}

int32_t send_signal(int32_t process, int32_t number) { return error_of(kill(process, number)); }
