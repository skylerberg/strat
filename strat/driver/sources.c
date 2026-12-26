#include "sources.strat.h"

#include <string.h>
#include <sys/stat.h>
#include <time.h>

void source_revision(strat_uint8_list path, strat_uint8_buffer *revision) {
  struct stat info;
  if (stat((const char *)path.data, &info) || !S_ISREG(info.st_mode)) return;
#ifdef __APPLE__
  struct timespec changed = info.st_ctimespec, modified = info.st_mtimespec;
#else
  struct timespec changed = info.st_ctim, modified = info.st_mtim;
#endif
  struct timespec now;
  if (clock_gettime(CLOCK_REALTIME, &now) || changed.tv_sec >= now.tv_sec) return;
  uint64_t fields[] = {info.st_dev, info.st_ino, info.st_size, changed.tv_sec, changed.tv_nsec,
                       modified.tv_sec, modified.tv_nsec};
  if (revision->capacity < sizeof fields) return;
  memcpy(revision->data, fields, sizeof fields);
  revision->length = sizeof fields;
}
