#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <libproc.h>
#endif

#include "calls.strat.h"

static int32_t error_of(int64_t result) { return result < 0 ? errno : 0; }

static int32_t record_read(strat_uint8_buffer *buffer, ssize_t count) {
  if (count < 0) return errno;
  buffer->length += (uint64_t)count;
  return 0;
}

static int32_t append_text(strat_uint8_buffer *buffer, const char *text) {
  uint64_t length = strlen(text);
  if (length > buffer->capacity - buffer->length) return ENAMETOOLONG;
  memcpy(buffer->data + buffer->length, text, length);
  buffer->length += length;
  return 0;
}

void release_descriptor(int32_t descriptor) { close(descriptor); }

int32_t adopt(int32_t number) { return number; }

int32_t number_of(int32_t descriptor) { return descriptor; }

int32_t close_file(int32_t descriptor) { return error_of(close(descriptor)); }

int32_t open_path(strat_uint8_list path, int32_t access, int32_t creation, bool appends, int32_t *error) {
  static const int accesses[] = { O_RDONLY, O_WRONLY, O_RDWR };
  static const int creations[] = { 0, O_CREAT, O_CREAT | O_TRUNC, O_CREAT | O_EXCL };
  int flags = accesses[access] | creations[creation] | (appends ? O_APPEND : 0) | O_CLOEXEC;
  int descriptor = open((const char *)path.data, flags, 0666);
  *error = error_of(descriptor);
  return descriptor;
}

int32_t duplicate_descriptor(int32_t number) { return fcntl(number, F_DUPFD_CLOEXEC, 3); }

int32_t make_nonblocking(int32_t number) {
  int flags = fcntl(number, F_GETFL);
  return flags < 0 ? errno : error_of(fcntl(number, F_SETFL, flags | O_NONBLOCK));
}

int32_t read_bytes(int32_t number, strat_uint8_buffer *buffer, uint64_t limit) {
  return record_read(buffer, read(number, buffer->data + buffer->length, limit));
}

int32_t read_bytes_at(int32_t number, strat_uint8_buffer *buffer, uint64_t limit, int64_t offset) {
  return record_read(buffer, pread(number, buffer->data + buffer->length, limit, offset));
}

static int32_t record_write(uint64_t *written, ssize_t count) {
  *written = count < 0 ? 0 : (uint64_t)count;
  return error_of(count);
}

int32_t write_bytes(int32_t number, strat_uint8_list bytes, uint64_t *written) {
  return record_write(written, write(number, bytes.data, bytes.length));
}

int32_t write_bytes_at(int32_t number, strat_uint8_list bytes, int64_t offset, uint64_t *written) {
  return record_write(written, pwrite(number, bytes.data, bytes.length, offset));
}

int32_t move_position(int32_t number, int64_t offset, int32_t origin, int64_t *position) {
  static const int origins[] = { SEEK_SET, SEEK_CUR, SEEK_END };
  *position = lseek(number, offset, origins[origin]);
  return error_of(*position);
}

int32_t change_length(int32_t number, int64_t length) { return error_of(ftruncate(number, length)); }

int32_t flush_file(int32_t number) { return error_of(fsync(number)); }

int64_t read_socket_timeout(int32_t number, bool is_writing) {
  struct timeval timeout;
  socklen_t length = sizeof timeout;
  if (getsockopt(number, SOL_SOCKET, is_writing ? SO_SNDTIMEO : SO_RCVTIMEO, &timeout, &length) != 0) return 0;
  if (timeout.tv_sec < 0 || timeout.tv_sec > INT64_MAX / INT64_C(1000000000) - 1) return 0;
  return timeout.tv_sec * INT64_C(1000000000) + timeout.tv_usec * INT64_C(1000);
}

int32_t poll_descriptor(int32_t number, bool is_writing, int32_t milliseconds, int32_t *ready_count) {
  struct pollfd request = { .fd = number, .events = is_writing ? POLLOUT : POLLIN };
  *ready_count = poll(&request, 1, milliseconds);
  return error_of(*ready_count);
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

struct stat *describe_path(strat_uint8_list path, bool follows_links, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status == NULL) abort();
  const char *name = (const char *)path.data;
  return owned_status(follows_links ? stat(name, status) : lstat(name, status), status, error);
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

int32_t create_directory(strat_uint8_list path) { return error_of(mkdir((const char *)path.data, 0777)); }

int32_t remove_path(strat_uint8_list path) { return error_of(remove((const char *)path.data)); }

int32_t rename_path(strat_uint8_list from, strat_uint8_list to) {
  return error_of(rename((const char *)from.data, (const char *)to.data));
}

int32_t link_path(strat_uint8_list target, strat_uint8_list link_name, bool is_symbolic) {
  const char *from = (const char *)target.data, *to = (const char *)link_name.data;
  return error_of(is_symbolic ? symlink(from, to) : link(from, to));
}

int32_t change_mode(strat_uint8_list path, uint32_t mode) { return error_of(chmod((const char *)path.data, (mode_t)mode)); }

int32_t change_modified(strat_uint8_list path, int64_t seconds, int64_t nanoseconds) {
  struct timespec times[] = { { .tv_nsec = UTIME_OMIT }, { .tv_sec = seconds, .tv_nsec = nanoseconds } };
  return error_of(utimensat(AT_FDCWD, (const char *)path.data, times, 0));
}

int32_t read_link_target(strat_uint8_list path, strat_uint8_buffer *target) {
  return record_read(target, readlink((const char *)path.data, (char *)target->data, target->capacity));
}

int32_t resolve_path(strat_uint8_list path, strat_uint8_buffer *resolved) {
  char *absolute = realpath((const char *)path.data, NULL);
  if (absolute == NULL) return errno;
  int32_t error = append_text(resolved, absolute);
  free(absolute);
  return error;
}

int32_t read_current_directory(strat_uint8_buffer *path) {
  if (getcwd((char *)path->data, path->capacity) == NULL) return errno;
  path->length = strlen((const char *)path->data);
  return 0;
}

int32_t read_executable_path(strat_uint8_buffer *path) {
#ifdef __APPLE__
  int length = proc_pidpath(getpid(), path->data, (uint32_t)path->capacity);
  return record_read(path, length > 0 ? length : -1);
#else
  return record_read(path, readlink("/proc/self/exe", (char *)path->data, path->capacity));
#endif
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
