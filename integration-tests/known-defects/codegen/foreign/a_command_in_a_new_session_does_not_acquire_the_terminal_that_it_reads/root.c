#define _GNU_SOURCE
#include "root.strat.h"

#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

bool link_to_new_terminal(const char *path) {
  int controller = posix_openpt(O_RDWR | O_NOCTTY);
  if (controller < 0 || grantpt(controller) != 0 || unlockpt(controller) != 0) return false;
  const char *name = ptsname(controller);
  return name != NULL && symlink(name, path) == 0;
}
