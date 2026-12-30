#include "root.strat.h"

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct simulated_limit {
  uint64_t current;
  uint64_t maximum;
};

#ifdef __linux__
typedef size_t group_count;
#else
typedef int group_count;
#endif

int setgroups(group_count count, const uint32_t *groups);
int setgid(uint32_t group);
int setuid(uint32_t user);
int setrlimit(int resource, const struct simulated_limit *limit);

static uint64_t hard_limit;
static bool is_unprivileged;

void set_simulated_hard_limit(uint64_t maximum) {
  hard_limit = maximum;
}

int setgroups(group_count count, const uint32_t *groups) {
  (void)count;
  (void)groups;
  return 0;
}

int setgid(uint32_t group) {
  (void)group;
  return 0;
}

int setuid(uint32_t user) {
  is_unprivileged = user != 0;
  return 0;
}

int setrlimit(int resource, const struct simulated_limit *limit) {
  (void)resource;
  if (is_unprivileged && limit->maximum > hard_limit) {
    errno = EPERM;
    return -1;
  }
  hard_limit = limit->maximum;
  return 0;
}
