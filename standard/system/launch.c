#ifndef _WIN32
#define _GNU_SOURCE
#include "launch.strat.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
#include <grp.h>
#include <sched.h>
#endif

int32_t executable_file(const char *path) {
  struct stat status;
  if (stat(path, &status) < 0) return errno;
  if (!S_ISREG(status.st_mode)) return EACCES;
  return access(path, X_OK) < 0 ? errno : 0;
}

int32_t replace_program(const char *path, strat_uint64_list arguments, strat_uint64_list variables) {
  execve(path, (char *const *)arguments.data, (char *const *)variables.data);
  return errno;
}

static void fail_child(int report) {
  int error = errno;
  while (write(report, &error, sizeof error) < 0 && errno == EINTR) {}
  _exit(127);
}

static void redirect_file(int report, int target, const char *path, int flags) {
  if (!*path) return;
  int fd = open(path, flags | O_NOCTTY, 0666);
  if (fd < 0) fail_child(report);
  if (fd == target) return;
  if (dup2(fd, target) < 0) fail_child(report);
  close(fd);
}

static int await_exec(int channel, pid_t pid) {
  int error;
  ssize_t size;
  do size = read(channel, &error, sizeof error); while (size < 0 && errno == EINTR);
  if (size == 0) return 0;
  if (size != sizeof error) {
    error = size < 0 ? errno : EIO;
    kill(pid, SIGKILL);
  }
  while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
  return error;
}

int32_t launch_program(const char *path, const char *directory, strat_uint64_list arguments, strat_uint64_list variables,
                       const char *terminal, const char *input, const char *output, const char *errors,
                       bool append_output, bool append_errors, bool merge_errors, strat_int32_list descriptors,
                       bool new_group, bool session, int32_t mask, bool set_nice, int32_t priority, strat_uint64_list limits,
                       bool change_identity, uint32_t user, uint32_t group, strat_uint32_list supplementary,
                       strat_uint32_list processors, int32_t *identifier) {
  if (change_identity && (user == UINT32_MAX || group == UINT32_MAX)) return EINVAL;
  if (descriptors.length % 2 || limits.length % 3 || supplementary.length > INT_MAX) return EINVAL;
  int minimum = 3;
  for (size_t i = 1; i < descriptors.length; i += 2) {
    int target = descriptors.data[i];
    if (target < 0 || target == INT_MAX) return EINVAL;
    for (size_t j = 1; j < i; j += 2) if (descriptors.data[j] == target) return EINVAL;
    if (minimum <= target) minimum = target + 1;
  }
#ifdef __linux__
  cpu_set_t affinity;
  CPU_ZERO(&affinity);
  for (size_t i = 0; i < processors.length; i++) {
    if (processors.data[i] >= CPU_SETSIZE) return EINVAL;
    CPU_SET(processors.data[i], &affinity);
  }
#else
  if (processors.length) return ENOTSUP;
#endif
  int channel[2];
#ifdef __linux__
  if (pipe2(channel, O_CLOEXEC) < 0) return errno;
#else
  if (pipe(channel) < 0) return errno;
  if (fcntl(channel[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(channel[1], F_SETFD, FD_CLOEXEC) < 0) {
    int error = errno;
    close(channel[0]);
    close(channel[1]);
    return error;
  }
#endif
  int report = fcntl(channel[1], F_DUPFD_CLOEXEC, minimum);
  int error = errno;
  close(channel[1]);
  if (report < 0) {
    close(channel[0]);
    return error;
  }
  int *sources = calloc(descriptors.length / 2 + 1, sizeof(int));
  size_t copied = 0;
  if (!sources) {
    error = ENOMEM;
    goto cleanup;
  }
  for (; copied < descriptors.length / 2; copied++) {
    sources[copied] = fcntl(descriptors.data[copied * 2], F_DUPFD_CLOEXEC, minimum);
    if (sources[copied] < 0) {
      error = errno;
      goto cleanup;
    }
  }
  sigset_t blocked, previous, empty;
  sigfillset(&blocked);
  sigemptyset(&empty);
  struct sigaction restored = { .sa_handler = SIG_DFL };
  sigemptyset(&restored.sa_mask);
  error = pthread_sigmask(SIG_SETMASK, &blocked, &previous);
  if (error) goto cleanup;
  pid_t pid = fork();
  if (pid == 0) {
    close(channel[0]);
    for (int number = 1; number < NSIG; number++) {
      if (number == SIGKILL || number == SIGSTOP) continue;
      if (sigaction(number, &restored, NULL) < 0 && errno != EINVAL) fail_child(report);
    }
    if (session && setsid() < 0) fail_child(report);
    if (new_group && setpgid(0, 0) < 0) fail_child(report);
    if (mask >= 0) umask(mask);
    if (set_nice && setpriority(PRIO_PROCESS, 0, priority) < 0) fail_child(report);
#ifdef __linux__
    if (processors.length && sched_setaffinity(0, sizeof affinity, &affinity) < 0) fail_child(report);
#endif
    if (change_identity) {
      if (setgroups(supplementary.length, supplementary.data) < 0) fail_child(report);
      if (setgid(group) < 0 || setuid(user) < 0) fail_child(report);
    }
    if (*directory && chdir(directory) < 0) fail_child(report);
    for (size_t i = 0; i < copied; i++) {
      if (dup2(sources[i], descriptors.data[i*2+1]) < 0) fail_child(report);
      close(sources[i]);
    }
    if (*terminal) {
      int slave = open(terminal, O_RDWR);
      if (slave < 0) fail_child(report);
      for (int target = 0; target < 3; target++) if (dup2(slave, target) < 0) fail_child(report);
      if (slave > 2) close(slave);
    } else {
      redirect_file(report, 0, input, O_RDONLY);
      redirect_file(report, 1, output, O_WRONLY | O_CREAT | (append_output ? O_APPEND : O_TRUNC));
      if (merge_errors) {
        if (dup2(1, 2) < 0) fail_child(report);
      } else {
        redirect_file(report, 2, errors, O_WRONLY | O_CREAT | (append_errors ? O_APPEND : O_TRUNC));
      }
    }
    for (size_t i = 0; i < limits.length; i += 3) {
      struct rlimit limit = { limits.data[i+1], limits.data[i+2] };
      if (setrlimit(limits.data[i], &limit) < 0) fail_child(report);
    }
    if (sigprocmask(SIG_SETMASK, &empty, NULL) < 0) fail_child(report);
    execve(path, (char *const *)arguments.data, (char *const *)variables.data);
    fail_child(report);
  }
  error = pid < 0 ? errno : 0;
  pthread_sigmask(SIG_SETMASK, &previous, NULL);
  if (pid > 0) *identifier = pid;
cleanup:
  close(report);
  for (size_t i = 0; i < copied; i++) close(sources[i]);
  free(sources);
  if (!error) error = await_exec(channel[0], *identifier);
  close(channel[0]);
  return error;
}
#endif
