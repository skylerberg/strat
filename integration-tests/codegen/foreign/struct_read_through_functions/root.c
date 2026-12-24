#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>

#include "root.strat.h"

struct stat *read_status(int32_t descriptor, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status != NULL && fstat(descriptor, status) == 0) return status;
  *error = errno;
  free(status);
  return NULL;
}

int64_t read_size(struct stat *status) { return status->st_size; }

void free_status(struct stat *status) { free(status); }
