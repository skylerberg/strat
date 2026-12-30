#define _GNU_SOURCE 1
#ifdef __MINGW32__
#define __USE_MINGW_ANSI_STDIO 0
#endif
#include "lmdb.strat.h"

#ifdef _WIN32
#define MDB_NO_TLS_CALLBACK
#include <string.h>
#define strdup _strdup
#else
#include "clone_file.h"
#endif
#include "vendor/mdb.c"
#include "vendor/midl.c"

#define MAP_SIZE ((size_t)1 << 38)
#define MAXIMUM_READERS 1024
#define KEY_CAPACITY 511
#define FORMAT_TABLE "format"

struct environment {
  MDB_env *handle;
  MDB_txn *transaction;
  MDB_cursor *cursor;
  MDB_dbi *tables;
  MDB_val key;
  MDB_val value;
};

void close_environment(struct environment *environment) {
  if (environment->cursor != NULL) mdb_cursor_close(environment->cursor);
  if (environment->transaction != NULL) mdb_txn_abort(environment->transaction);
  if (environment->handle != NULL) mdb_env_close(environment->handle);
  free(environment->tables);
  free(environment);
}

static void close_cursor(struct environment *environment) {
  if (environment->cursor != NULL) mdb_cursor_close(environment->cursor);
  environment->cursor = NULL;
}

void abort_transaction(struct environment *environment) {
  close_cursor(environment);
  mdb_txn_abort(environment->transaction);
  environment->transaction = NULL;
}

static int load_tables(struct environment *environment, strat_uint8_list names, uint64_t count, strat_uint8_list format,
                       bool creates_missing) {
  int flags = creates_missing ? MDB_CREATE : 0;
  MDB_dbi format_table;
  int code = mdb_txn_begin(environment->handle, NULL, creates_missing ? 0 : MDB_RDONLY, &environment->transaction);
  if (code != MDB_SUCCESS) return code;
  code = mdb_dbi_open(environment->transaction, FORMAT_TABLE, flags, &format_table);
  if (code != MDB_SUCCESS) return code;
  MDB_val key = { .mv_size = sizeof FORMAT_TABLE, .mv_data = FORMAT_TABLE }, stored;
  code = mdb_get(environment->transaction, format_table, &key, &stored);
  if (code == MDB_NOTFOUND && creates_missing) {
    MDB_val written = { .mv_size = format.length, .mv_data = (void *)format.data };
    code = mdb_put(environment->transaction, format_table, &key, &written, 0);
    if (code != MDB_SUCCESS) return code;
  } else if (code != MDB_SUCCESS) {
    return code;
  } else if (stored.mv_size != format.length || memcmp(stored.mv_data, format.data, format.length) != 0) {
    return MDB_VERSION_MISMATCH;
  }
  const char *name = (const char *)names.data;
  for (uint64_t index = 0; index < count; index++) {
    code = mdb_dbi_open(environment->transaction, name, flags, &environment->tables[index]);
    if (code != MDB_SUCCESS) return code;
    name += strlen(name) + 1;
  }
  code = mdb_txn_commit(environment->transaction);
  environment->transaction = NULL;
  return code;
}

static int open_tables(struct environment *environment, strat_uint8_list names, uint64_t count, strat_uint8_list format,
                       bool is_read_only) {
  int code = load_tables(environment, names, count, format, false);
  if (code != MDB_NOTFOUND) return code;
  if (is_read_only) return MDB_VERSION_MISMATCH;
  abort_transaction(environment);
  return load_tables(environment, names, count, format, true);
}

struct environment *open_environment(strat_uint8_list path, strat_uint8_list names, uint64_t count,
                                     strat_uint8_list format, bool is_read_only, bool survives_power_loss,
                                     int32_t *error) {
  *error = ENOMEM;
  struct environment *environment = calloc(1, sizeof *environment);
  if (environment == NULL) return NULL;
  environment->tables = calloc(count + 1, sizeof *environment->tables);
  int dead_readers = 0;
  int code = environment->tables == NULL ? ENOMEM : mdb_env_create(&environment->handle);
  if (code == MDB_SUCCESS) code = mdb_env_set_mapsize(environment->handle, MAP_SIZE);
  if (code == MDB_SUCCESS) code = mdb_env_set_maxreaders(environment->handle, MAXIMUM_READERS);
  if (code == MDB_SUCCESS) code = mdb_env_set_maxdbs(environment->handle, (MDB_dbi)(count + 1));
  unsigned int flags = MDB_NOSUBDIR | MDB_NOTLS | MDB_NORDAHEAD | (is_read_only ? MDB_RDONLY : 0)
      | (survives_power_loss ? 0 : MDB_NOSYNC);
  if (code == MDB_SUCCESS) code = mdb_env_open(environment->handle, (const char *)path.data, flags, 0644);
  if (code == MDB_SUCCESS) code = mdb_reader_check(environment->handle, &dead_readers);
  if (code == MDB_SUCCESS) code = open_tables(environment, names, count, format, is_read_only);
  *error = code;
  if (code == MDB_SUCCESS) return environment;
  close_environment(environment);
  return NULL;
}

int32_t begin_transaction(struct environment *environment, bool is_read_only) {
  return mdb_txn_begin(environment->handle, NULL, is_read_only ? MDB_RDONLY : 0, &environment->transaction);
}

int32_t commit_transaction(struct environment *environment) {
  close_cursor(environment);
  int code = mdb_txn_commit(environment->transaction);
  environment->transaction = NULL;
  return code;
}

static MDB_val stored_key(strat_uint8_list key, uint8_t *buffer) {
  buffer[0] = 0;
  if (key.length > 0) memcpy(buffer + 1, key.data, key.length);
  return (MDB_val){ .mv_size = key.length + 1, .mv_data = buffer };
}

int32_t put_entry(struct environment *environment, uint64_t table, strat_uint8_list key, strat_uint8_list value) {
  uint8_t buffer[KEY_CAPACITY];
  MDB_val stored = stored_key(key, buffer), bytes = { .mv_size = value.length, .mv_data = (void *)value.data };
  return mdb_put(environment->transaction, environment->tables[table], &stored, &bytes, 0);
}

int32_t delete_entry(struct environment *environment, uint64_t table, strat_uint8_list key) {
  uint8_t buffer[KEY_CAPACITY];
  MDB_val stored = stored_key(key, buffer);
  return mdb_del(environment->transaction, environment->tables[table], &stored, NULL);
}

int32_t find_entry(struct environment *environment, uint64_t table, strat_uint8_list key, uint64_t *value_length) {
  uint8_t buffer[KEY_CAPACITY];
  environment->key = stored_key(key, buffer);
  int code = mdb_get(environment->transaction, environment->tables[table], &environment->key, &environment->value);
  environment->key = (MDB_val){ 0 };
  *value_length = code == MDB_SUCCESS ? environment->value.mv_size : 0;
  return code;
}

static int32_t report_entry(struct environment *environment, int code, uint64_t *key_length, uint64_t *value_length) {
  *key_length = code == MDB_SUCCESS ? environment->key.mv_size - 1 : 0;
  *value_length = code == MDB_SUCCESS ? environment->value.mv_size : 0;
  return code;
}

int32_t seek_entry(struct environment *environment, uint64_t table, strat_uint8_list key, uint64_t *key_length,
                   uint64_t *value_length) {
  uint8_t buffer[KEY_CAPACITY];
  close_cursor(environment);
  int code = mdb_cursor_open(environment->transaction, environment->tables[table], &environment->cursor);
  if (code != MDB_SUCCESS) return code;
  environment->key = stored_key(key, buffer);
  code = mdb_cursor_get(environment->cursor, &environment->key, &environment->value, MDB_SET_RANGE);
  return report_entry(environment, code, key_length, value_length);
}

int32_t advance_entry(struct environment *environment, uint64_t *key_length, uint64_t *value_length) {
  int code = mdb_cursor_get(environment->cursor, &environment->key, &environment->value, MDB_NEXT);
  return report_entry(environment, code, key_length, value_length);
}

void copy_key(struct environment *environment, strat_uint8_buffer *output) {
  memcpy(output->data, (const uint8_t *)environment->key.mv_data + 1, output->length);
}

void copy_value(struct environment *environment, strat_uint8_buffer *output) {
  if (output->length > 0) memcpy(output->data, environment->value.mv_data, output->length);
}

int32_t clone_environment(struct environment *environment, strat_uint8_list destination, bool is_read_only) {
  const char *path = (const char *)destination.data;
  if (is_read_only) return mdb_env_copy2(environment->handle, path, MDB_CP_COMPACT);
#ifdef _WIN32
  return mdb_env_copy(environment->handle, path);
#else
  mdb_filehandle_t descriptor;
  int code = mdb_env_get_fd(environment->handle, &descriptor);
  if (code == MDB_SUCCESS) code = begin_transaction(environment, false);
  if (code != MDB_SUCCESS) return code;
  code = clone_file(descriptor, path);
  abort_transaction(environment);
  return code;
#endif
}

int32_t classify_code(int32_t code) {
  switch (code) {
    case MDB_SUCCESS: return 0;
    case MDB_NOTFOUND: return 1;
#ifdef _WIN32
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND: return 2;
    case ERROR_ALREADY_EXISTS:
    case ERROR_FILE_EXISTS: return 3;
    case ERROR_BUSY:
    case ERROR_SHARING_VIOLATION:
    case ERROR_LOCK_VIOLATION:
#else
    case ENOENT: return 2;
    case EEXIST: return 3;
    case EBUSY:
    case EAGAIN:
#endif
    case MDB_READERS_FULL: return 4;
    case MDB_VERSION_MISMATCH: return 5;
    case MDB_CORRUPTED:
    case MDB_PAGE_NOTFOUND:
    case MDB_PANIC:
    case MDB_INVALID: return 6;
    default: return 7;
  }
}

uint64_t describe_code(int32_t code, strat_uint8_buffer *output) {
#ifdef _WIN32
  if (code > 0 && code != ENOMEM && code != EINVAL) {
    wchar_t message[256];
    DWORD length = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, code, 0,
                                   message, sizeof message / sizeof *message, NULL);
    if (length != 0 && output->capacity > 0) {
      int bytes = WideCharToMultiByte(CP_UTF8, 0, message, length, (char *)output->data, (int)output->capacity, NULL, NULL);
      if (bytes > 0) {
        output->length = bytes;
        return bytes;
      }
    }
    char fallback[48];
    int bytes = snprintf(fallback, sizeof fallback, "Windows error %d", code);
    output->length = bytes < output->capacity ? bytes : output->capacity;
    memcpy(output->data, fallback, output->length);
    return output->length;
  }
#endif
  const char *message = mdb_strerror(code);
  uint64_t length = strlen(message);
  if (length > output->capacity) length = output->capacity;
  memcpy(output->data, message, length);
  output->length = length;
  return length;
}
