#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>

#include "directories.strat.h"

DIR *open_directory(strat_uint8_list path, int32_t *error) {
  DIR *stream = opendir((const char *)path.data);
  *error = stream == NULL ? errno : 0;
  return stream;
}

static int32_t classify_mode(mode_t mode) { return S_ISREG(mode) ? 0 : S_ISDIR(mode) ? 1 : S_ISLNK(mode) ? 2 : 3; }

static int32_t classify_entry(DIR *stream, const struct dirent *entry) {
  switch (entry->d_type) {
    case DT_REG: return 0;
    case DT_DIR: return 1;
    case DT_LNK: return 2;
    case DT_UNKNOWN: {
      struct stat status;
      int outcome = fstatat(dirfd(stream), entry->d_name, &status, AT_SYMLINK_NOFOLLOW);
      return outcome == 0 ? classify_mode(status.st_mode) : 3;
    }
    default: return 3;
  }
}

bool read_entry(DIR *stream, strat_uint8_buffer *name, int32_t *kind, int32_t *error) {
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(stream);
    *error = entry == NULL ? errno : 0;
    if (entry == NULL) return false;
    if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
    uint64_t length = strlen(entry->d_name);
    if (length > name->capacity) {
      *error = ENAMETOOLONG;
      return false;
    }
    memcpy(name->data, entry->d_name, length);
    name->length = length;
    *kind = classify_entry(stream, entry);
    return true;
  }
}
