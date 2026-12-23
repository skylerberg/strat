#include "environment.strat.h"

#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

static void copy_text(const char *text, strat_uint8_buffer *output) {
  uint64_t length = text == NULL ? 0 : strlen(text);
  output->length = length < output->capacity ? length : output->capacity;
  if (output->length > 0) memcpy(output->data, text, output->length);
}

static int64_t measure(const char *text) { return text == NULL ? -1 : (int64_t)strlen(text); }

static const char *find_entry(uint64_t index) {
  if (environ == NULL) return NULL;
  for (uint64_t position = 0; environ[position] != NULL; position++) {
    if (position == index) return environ[position];
  }
  return NULL;
}

int64_t measure_variable(strat_uint8_list name) { return measure(getenv((const char *)name.data)); }

void read_variable(strat_uint8_list name, strat_uint8_buffer *value) { copy_text(getenv((const char *)name.data), value); }

int64_t measure_entry(uint64_t index) { return measure(find_entry(index)); }

void read_entry(uint64_t index, strat_uint8_buffer *entry) { copy_text(find_entry(index), entry); }

void read_host_name(strat_uint8_buffer *name) {
  char text[256] = { 0 };
  if (gethostname(text, sizeof text - 1) == 0) copy_text(text, name);
}

int64_t count_processors(void) { return sysconf(_SC_NPROCESSORS_ONLN); }

int32_t identify_process(void) { return getpid(); }

int32_t identify_system(void) {
#if defined(__linux__)
  return 1;
#elif defined(__APPLE__)
  return 2;
#else
  return 0;
#endif
}

int32_t identify_architecture(void) {
#if defined(__x86_64__)
  return 1;
#elif defined(__aarch64__)
  return 2;
#else
  return 0;
#endif
}
