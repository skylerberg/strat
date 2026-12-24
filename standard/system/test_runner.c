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

uint32_t strat_runtime_test_count(void);
uint32_t strat_runtime_test_time_limit(void);
uint32_t strat_runtime_test_group(uint32_t index);
const char *strat_runtime_test_name(uint32_t index);
uint64_t strat_runtime_live_blocks(void);
void strat_runtime_report_tests_to(int32_t descriptor);

uint32_t count_tests(void) { return strat_runtime_test_count(); }

uint32_t read_time_limit(void) { return strat_runtime_test_time_limit(); }

uint32_t find_test_group(uint32_t index) { return strat_runtime_test_group(index); }

uint64_t measure_test_name(uint32_t index) { return strlen(strat_runtime_test_name(index)); }

void read_test_name(uint32_t index, strat_uint8_buffer *name) {
  const char *text = strat_runtime_test_name(index);
  uint64_t length = strlen(text);
  if (length > name->capacity) abort();
  if (length > 0) memcpy(name->data, text, length);
  name->length = length;
}

uint64_t count_live_blocks(void) { return strat_runtime_live_blocks(); }

void report_tests_to(int32_t descriptor) { strat_runtime_report_tests_to(descriptor); }

bool open_pipe(int32_t *reader, int32_t *writer) {
  int ends[2];
  if (pipe(ends) != 0) return false;
  if (fcntl(ends[0], F_SETFD, FD_CLOEXEC) != 0 || fcntl(ends[1], F_SETFD, FD_CLOEXEC) != 0) return false;
  *reader = ends[0];
  *writer = ends[1];
  return true;
}

bool fill_standard_descriptors(void) {
  int descriptor;
  do descriptor = open("/dev/null", O_RDWR); while (descriptor >= 0 && descriptor <= STDERR_FILENO);
  return descriptor >= 0 && close(descriptor) == 0;
}

static int coordinator_life[2] = { -1, -1 };

static bool open_coordinator_life(void) {
  if (coordinator_life[1] >= 0) return true;
  return pipe(coordinator_life) == 0 && fcntl(coordinator_life[0], F_SETFD, FD_CLOEXEC) == 0
    && fcntl(coordinator_life[1], F_SETFD, FD_CLOEXEC) == 0;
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

static bool lead_group(void) {
  void *followed = (void *)(intptr_t)coordinator_life[0];
  close(coordinator_life[1]);
  coordinator_life[0] = coordinator_life[1] = -1;
  if (setpgid(0, 0) != 0 || !discard_input()) return false;
  sigset_t every_signal, previous;
  sigfillset(&every_signal);
  pthread_sigmask(SIG_SETMASK, &every_signal, &previous);
  pthread_t watcher;
  bool is_watched = pthread_create(&watcher, NULL, follow_coordinator, followed) == 0 && pthread_detach(watcher) == 0;
  pthread_sigmask(SIG_SETMASK, &previous, NULL);
  return is_watched;
}

int32_t fork_worker(void) {
  if (!open_coordinator_life()) return -1;
  pid_t process = fork();
  if (process > 0) setpgid(process, process);
  if (process == 0 && !lead_group()) _exit(1);
  return process;
}

bool redirect_output(int32_t descriptor) {
  return dup2(descriptor, STDOUT_FILENO) >= 0 && dup2(descriptor, STDERR_FILENO) >= 0;
}

void end_process(int32_t code) { _exit(code); }

void close_end(int32_t descriptor) { close(descriptor); }

void kill_worker(int32_t process) { kill(-process, SIGKILL); }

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
