#include "test_runner.strat.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

const char *strat_runtime_test_name(uint32_t index);

uint64_t measure_test_name(uint32_t index) { return strlen(strat_runtime_test_name(index)); }

void read_test_name(uint32_t index, strat_uint8_buffer *name) {
  const char *text = strat_runtime_test_name(index);
  uint64_t length = strlen(text);
  if (length > name->capacity) abort();
  if (length > 0) memcpy(name->data, text, length);
  name->length = length;
}

bool fill_standard_descriptors(void) {
  int descriptor;
  do descriptor = open("/dev/null", O_RDWR); while (descriptor >= 0 && descriptor <= STDERR_FILENO);
  return descriptor >= 0 && close(descriptor) == 0;
}

static void *follow_coordinator(void *descriptor) {
  char byte;
  while (read((int)(intptr_t)descriptor, &byte, 1) < 0 && errno == EINTR) {}
  kill(0, SIGKILL);
  return NULL;
}

static bool discard_input(void) {
  int empty = open("/dev/null", O_RDONLY);
  if (empty < 0 || dup2(empty, STDIN_FILENO) < 0) return false;
  if (empty != STDIN_FILENO) close(empty);
  return true;
}

static bool enter_own_group(void) {
  while (getpgrp() != getpid()) {
    if (setpgid(0, 0) != 0 && errno != EPERM) return false;
  }
  return true;
}

static bool lead_group(int reader, int writer) {
  void *followed = (void *)(intptr_t)reader;
  close(writer);
  if (!enter_own_group() || !discard_input()) return false;
  sigset_t every_signal, previous;
  sigfillset(&every_signal);
  pthread_sigmask(SIG_SETMASK, &every_signal, &previous);
  pthread_t watcher;
  bool is_watched = pthread_create(&watcher, NULL, follow_coordinator, followed) == 0 && pthread_detach(watcher) == 0;
  pthread_sigmask(SIG_SETMASK, &previous, NULL);
  return is_watched;
}

int32_t fork_worker(int32_t reader, int32_t writer) {
  pid_t process = fork();
  if (process > 0) setpgid(process, process);
  if (process == 0 && !lead_group(reader, writer)) _exit(1);
  return process;
}

void end_group(int32_t process) {
  siginfo_t ended;
  int error;
  while ((error = waitid(P_PID, (id_t)process, &ended, WEXITED | WNOWAIT)) != 0 && errno == EINTR) {}
  if (error == 0) kill(-process, SIGKILL);
}

static int find_report_pipe(void) {
  struct stat status;
  return fstat(STDOUT_FILENO, &status) == 0 && S_ISFIFO(status.st_mode) ? STDOUT_FILENO : -1;
}

bool await_readable(strat_int32_list descriptors, strat_uint8_buffer *readable, int32_t milliseconds, int32_t *error) {
  struct pollfd *requests = calloc(descriptors.length + 1, sizeof *requests);
  if (requests == NULL || readable->capacity < descriptors.length) abort();
  for (uint64_t index = 0; index < descriptors.length; index++) {
    requests[index] = (struct pollfd){ .fd = descriptors.data[index], .events = POLLIN };
  }
  struct pollfd *report = &requests[descriptors.length];
  *report = (struct pollfd){ .fd = find_report_pipe(), .events = POLLHUP };
  int count = poll(requests, (nfds_t)descriptors.length + 1, milliseconds);
  *error = count < 0 ? errno : 0;
  if (count > 0 && (report->revents & (POLLHUP | POLLERR)) != 0) _exit(1);
  for (uint64_t index = 0; index < descriptors.length; index++) {
    readable->data[index] = count > 0 && (requests[index].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0;
  }
  readable->length = descriptors.length;
  free(requests);
  return count >= 0;
}
