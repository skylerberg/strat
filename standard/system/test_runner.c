#include "test_runner.strat.h"

#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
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
  *reader = ends[0];
  *writer = ends[1];
  return true;
}

int32_t fork_worker(void) { return fork(); }

bool redirect_output(int32_t descriptor) {
  return dup2(descriptor, STDOUT_FILENO) >= 0 && dup2(descriptor, STDERR_FILENO) >= 0;
}

void end_process(int32_t code) { _exit(code); }

void close_end(int32_t descriptor) { close(descriptor); }

void kill_worker(int32_t process) { kill(process, SIGKILL); }

bool await_readable(strat_int32_list descriptors, strat_uint8_buffer *readable, int32_t milliseconds, int32_t *error) {
  struct pollfd *requests = calloc(descriptors.length > 0 ? descriptors.length : 1, sizeof *requests);
  if (requests == NULL || readable->capacity < descriptors.length) abort();
  for (uint64_t index = 0; index < descriptors.length; index++) {
    requests[index] = (struct pollfd){ .fd = descriptors.data[index], .events = POLLIN };
  }
  int count = poll(requests, (nfds_t)descriptors.length, milliseconds);
  *error = count < 0 ? errno : 0;
  for (uint64_t index = 0; index < descriptors.length; index++) {
    readable->data[index] = count > 0 && (requests[index].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0;
  }
  readable->length = descriptors.length;
  free(requests);
  return count >= 0;
}
