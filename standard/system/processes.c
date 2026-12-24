#include "processes.strat.h"

#include "descriptors.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static char **split_texts(strat_uint8_list texts) {
  size_t count = 0;
  for (uint64_t index = 0; index < texts.length; index++) count += texts.data[index] == 0;
  char **pointers = calloc(count + 1, sizeof *pointers);
  if (pointers == NULL) return NULL;
  const char *next = (const char *)texts.data;
  for (size_t index = 0; index < count; index++) {
    pointers[index] = (char *)next;
    next += strlen(next) + 1;
  }
  return pointers;
}

static void close_end(int *end) {
  if (*end >= 0) close(*end);
  *end = -1;
}

static int inherit(posix_spawn_file_actions_t *actions, int descriptor) {
#ifdef __APPLE__
  if (fcntl(descriptor, F_GETFD) >= 0) return posix_spawn_file_actions_addinherit_np(actions, descriptor);
#else
  (void)actions;
  (void)descriptor;
#endif
  return 0;
}

static int redirect(posix_spawn_file_actions_t *actions, int descriptor, int32_t mode, int *ours, int *theirs) {
  bool child_reads = descriptor == STDIN_FILENO;
  if (mode == 0) return inherit(actions, descriptor);
  if (mode == 1) {
    return posix_spawn_file_actions_addopen(actions, descriptor, "/dev/null", child_reads ? O_RDONLY : O_WRONLY, 0);
  }
  int ends[2];
  if (open_private_pipe(ends) != 0) return errno;
  *ours = ends[child_reads ? 1 : 0];
  *theirs = ends[child_reads ? 0 : 1];
  int flags = fcntl(*ours, F_GETFL);
  if (flags < 0 || fcntl(*ours, F_SETFL, flags | O_NONBLOCK) != 0) return errno;
  return posix_spawn_file_actions_adddup2(actions, *theirs, descriptor);
}

static short list_spawn_flags(void) {
  short flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF;
#ifdef __APPLE__
  flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
  return flags;
}

static int set_attributes(posix_spawnattr_t *attributes) {
  sigset_t signals;
  sigemptyset(&signals);
  int error = posix_spawnattr_setsigmask(attributes, &signals);
  sigaddset(&signals, SIGPIPE);
  if (error == 0) error = posix_spawnattr_setsigdefault(attributes, &signals);
  if (error == 0) error = posix_spawnattr_setflags(attributes, list_spawn_flags());
  return error;
}

static int start_program(int32_t *process, posix_spawn_file_actions_t *actions, strat_uint8_list arguments,
                         strat_uint8_list variables) {
  posix_spawnattr_t attributes;
  int error = posix_spawnattr_init(&attributes);
  if (error != 0) return error;
  char **argument_pointers = split_texts(arguments), **variable_pointers = split_texts(variables);
  if (argument_pointers == NULL || variable_pointers == NULL) error = ENOMEM;
  if (error == 0 && argument_pointers[0] == NULL) error = EINVAL;
  if (error == 0) error = set_attributes(&attributes);
  if (error == 0) {
    error = posix_spawnp(process, argument_pointers[0], actions, &attributes, argument_pointers, variable_pointers);
  }
  free(argument_pointers);
  free(variable_pointers);
  posix_spawnattr_destroy(&attributes);
  return error;
}

int32_t spawn_program(strat_uint8_list arguments, strat_uint8_list variables, strat_uint8_list directory,
                      int32_t input_mode, int32_t output_mode, int32_t error_mode, int32_t *process, int32_t *input,
                      int32_t *output, int32_t *error_output) {
  posix_spawn_file_actions_t actions;
  int error = posix_spawn_file_actions_init(&actions);
  if (error != 0) return error;
  const int32_t modes[] = { input_mode, output_mode, error_mode };
  int ours[] = { -1, -1, -1 }, theirs[] = { -1, -1, -1 };
  for (int descriptor = 0; descriptor < 3 && error == 0; descriptor++) {
    error = redirect(&actions, descriptor, modes[descriptor], &ours[descriptor], &theirs[descriptor]);
  }
  if (error == 0 && directory.length > 0) {
    error = posix_spawn_file_actions_addchdir_np(&actions, (const char *)directory.data);
  }
  if (error == 0) error = start_program(process, &actions, arguments, variables);
  posix_spawn_file_actions_destroy(&actions);
  for (int descriptor = 0; descriptor < 3; descriptor++) {
    close_end(&theirs[descriptor]);
    if (error != 0) close_end(&ours[descriptor]);
  }
  *input = ours[0];
  *output = ours[1];
  *error_output = ours[2];
  return error;
}

void await_output(int32_t output, int32_t error_output) {
  struct pollfd requests[] = { { .fd = output, .events = POLLIN }, { .fd = error_output, .events = POLLIN } };
  poll(requests, 2, -1);
}

void end_program(int32_t process) {
  if (waitpid(process, NULL, WNOHANG) != 0) return;
  kill(process, SIGKILL);
  while (waitpid(process, NULL, 0) < 0 && errno == EINTR) {}
}
