#include "sqlite.strat.h"

#include <errno.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <unistd.h>
#endif

#define COLUMNS 32
#define INPUT_TYPE "strat_query_input"

struct query_input {
  const strat_uint8_list *pending;
};

typedef strat_callback_uint64_uint64_uint64_int32_int32 row_decoder;

struct rows_table {
  sqlite3_vtab base;
  row_decoder decode;
};

struct field {
  int kind;
  uint64_t value, start;
};

struct rows_cursor {
  sqlite3_vtab_cursor base;
  struct query_input *input;
  uint8_t *bytes;
  uint64_t length, offset;
  struct field fields[COLUMNS];
  int width;
  sqlite3_int64 ordinal;
  bool is_done;
};

static int rows_connect(sqlite3 *connection, void *context, int count, const char *const *arguments,
                        sqlite3_vtab **table, char **error) {
  (void)count, (void)arguments, (void)error;
  int code = sqlite3_declare_vtab(connection,
      "CREATE TABLE x(c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10,c11,c12,c13,c14,c15,c16,c17,c18,c19,c20,"
      "c21,c22,c23,c24,c25,c26,c27,c28,c29,c30,c31,input HIDDEN)");
  if (code != SQLITE_OK) return code;
  struct rows_table *rows = calloc(1, sizeof *rows);
  if (rows == NULL) return SQLITE_NOMEM;
  rows->decode = *(row_decoder *)context;
  *table = &rows->base;
  return SQLITE_OK;
}

static int rows_disconnect(sqlite3_vtab *table) {
  free(table);
  return SQLITE_OK;
}

static int rows_best_index(sqlite3_vtab *table, sqlite3_index_info *info) {
  (void)table;
  for (int index = 0; index < info->nConstraint; index++) {
    if (info->aConstraint[index].iColumn == COLUMNS && info->aConstraint[index].usable
        && info->aConstraint[index].op == SQLITE_INDEX_CONSTRAINT_EQ) {
      info->aConstraintUsage[index].argvIndex = 1;
      info->aConstraintUsage[index].omit = 1;
      info->estimatedCost = 100;
      return SQLITE_OK;
    }
  }
  return SQLITE_CONSTRAINT;
}

static int rows_open(sqlite3_vtab *table, sqlite3_vtab_cursor **output) {
  (void)table;
  struct rows_cursor *cursor = calloc(1, sizeof *cursor);
  if (cursor == NULL) return SQLITE_NOMEM;
  *output = &cursor->base;
  return SQLITE_OK;
}

static int rows_close(sqlite3_vtab_cursor *base) {
  struct rows_cursor *cursor = (struct rows_cursor *)base;
  free(cursor->bytes);
  free(cursor);
  return SQLITE_OK;
}

void store_field(uint64_t cursor, int32_t column, int32_t kind, uint64_t value, uint64_t start) {
  struct rows_cursor *rows = (struct rows_cursor *)(uintptr_t)cursor;
  rows->fields[column] = (struct field){ kind, value, rows->offset + start };
}

void finish_row(uint64_t cursor, int32_t width, uint64_t consumed) {
  struct rows_cursor *rows = (struct rows_cursor *)(uintptr_t)cursor;
  rows->width = width;
  rows->offset += consumed;
}

static int load_batch(struct rows_cursor *cursor, const void *bytes, uint64_t length) {
  if (length > cursor->length) {
    uint8_t *storage = realloc(cursor->bytes, length);
    if (storage == NULL) return SQLITE_NOMEM;
    cursor->bytes = storage;
  }
  if (length > 0) memcpy(cursor->bytes, bytes, length);
  cursor->length = length;
  cursor->offset = 0;
  return SQLITE_OK;
}

static int advance(struct rows_cursor *cursor) {
  if (cursor->input != NULL) {
    const strat_uint8_list *pending = cursor->input->pending;
    if (pending == NULL) return SQLITE_MISMATCH;
    cursor->input->pending = NULL;
    int code = load_batch(cursor, pending->data, pending->length);
    if (code != SQLITE_OK) return code;
  }
  if (cursor->offset == cursor->length) {
    cursor->is_done = true;
    return SQLITE_OK;
  }
  row_decoder decode = ((struct rows_table *)cursor->base.pVtab)->decode;
  return decode.call(decode.context, (uintptr_t)cursor, (uintptr_t)(cursor->bytes + cursor->offset),
                     cursor->length - cursor->offset, cursor->width);
}

static int rows_filter(sqlite3_vtab_cursor *base, int plan, const char *plan_text, int count, sqlite3_value **values) {
  (void)plan, (void)plan_text;
  struct rows_cursor *cursor = (struct rows_cursor *)base;
  if (count != 1) return SQLITE_MISMATCH;
  cursor->ordinal = 0;
  cursor->width = 0;
  cursor->is_done = false;
  cursor->input = sqlite3_value_pointer(values[0], INPUT_TYPE);
  if (cursor->input == NULL) {
    if (sqlite3_value_type(values[0]) != SQLITE_BLOB) return SQLITE_MISMATCH;
    const void *bytes = sqlite3_value_blob(values[0]);
    int code = load_batch(cursor, bytes, (uint64_t)sqlite3_value_bytes(values[0]));
    if (code != SQLITE_OK) return code;
  }
  return advance(cursor);
}

static int rows_next(sqlite3_vtab_cursor *base) {
  struct rows_cursor *cursor = (struct rows_cursor *)base;
  cursor->ordinal++;
  return advance(cursor);
}

static int rows_eof(sqlite3_vtab_cursor *base) { return ((struct rows_cursor *)base)->is_done; }

static int rows_column(sqlite3_vtab_cursor *base, sqlite3_context *context, int column) {
  struct rows_cursor *cursor = (struct rows_cursor *)base;
  if (column == COLUMNS) {
    sqlite3_result_blob64(context, cursor->length > 0 ? (void *)cursor->bytes : "", cursor->length, SQLITE_TRANSIENT);
    return SQLITE_OK;
  }
  if (column < 0 || column >= cursor->width) return SQLITE_MISMATCH;
  struct field *field = &cursor->fields[column];
  if (field->kind == SQLITE_NULL) sqlite3_result_null(context);
  else if (field->kind == SQLITE_INTEGER) sqlite3_result_int64(context, (sqlite3_int64)field->value);
  else sqlite3_result_blob64(context, cursor->bytes + field->start, field->value, SQLITE_TRANSIENT);
  return SQLITE_OK;
}

static int rows_rowid(sqlite3_vtab_cursor *base, sqlite3_int64 *rowid) {
  *rowid = ((struct rows_cursor *)base)->ordinal;
  return SQLITE_OK;
}

static const sqlite3_module rows_module = {
  .iVersion = 1,
  .xConnect = rows_connect,
  .xBestIndex = rows_best_index,
  .xDisconnect = rows_disconnect,
  .xOpen = rows_open,
  .xClose = rows_close,
  .xFilter = rows_filter,
  .xNext = rows_next,
  .xEof = rows_eof,
  .xColumn = rows_column,
  .xRowid = rows_rowid,
};

static int authorize(void *is_memory, int action, const char *first, const char *second, const char *database, const char *trigger) {
  (void)second, (void)database, (void)trigger;
  if (action == SQLITE_ATTACH) return SQLITE_DENY;
  if (is_memory != NULL && action == SQLITE_PRAGMA && first != NULL && sqlite3_stricmp(first, "temp_store") == 0) return SQLITE_DENY;
  return SQLITE_OK;
}

sqlite3 *open_connection(const char *path, int32_t flags, int32_t *code) {
  sqlite3 *connection = NULL;
  *code = sqlite3_open_v2(path, &connection, flags, NULL);
  return connection;
}

int32_t execute_settings(sqlite3 *connection, const char *sql) {
  return sqlite3_exec(connection, sql, NULL, NULL, NULL);
}

int32_t restrict_connection(sqlite3 *connection, bool is_memory) {
  return sqlite3_set_authorizer(connection, authorize, is_memory ? connection : NULL);
}

int32_t register_rows(sqlite3 *connection, row_decoder decode) {
  row_decoder *callback = malloc(sizeof *callback);
  if (callback == NULL) return SQLITE_NOMEM;
  *callback = decode;
  return sqlite3_create_module_v2(connection, "strat_rows", &rows_module, callback, free);
}

sqlite3_stmt *prepare(sqlite3 *connection, strat_uint8_list sql, uint64_t *consumed, int32_t *code) {
  sqlite3_stmt *statement = NULL;
  const char *text = (const char *)sql.data, *rest = NULL;
  *code = sqlite3_prepare_v2(connection, text, (int)sql.length, &statement, &rest);
  *consumed = rest == NULL ? sql.length : (uint64_t)(rest - text);
  return statement;
}

int32_t bind_text(sqlite3_stmt *statement, int32_t index, strat_uint8_list value) {
  return sqlite3_bind_text64(statement, index, (const char *)value.data, value.length, SQLITE_TRANSIENT, SQLITE_UTF8);
}

int32_t bind_blob(sqlite3_stmt *statement, int32_t index, strat_uint8_list value) {
  return sqlite3_bind_blob64(statement, index, value.data, value.length, SQLITE_TRANSIENT);
}

void read_column(sqlite3_stmt *statement, int32_t column, bool is_text, strat_callback_uint64_uint64_nothing receive) {
  const void *bytes = is_text ? (const void *)sqlite3_column_text(statement, column) : sqlite3_column_blob(statement, column);
  if (bytes != NULL) receive.call(receive.context, (uintptr_t)bytes, (uint64_t)sqlite3_column_bytes(statement, column));
}

int64_t count_changes(sqlite3 *connection) {
#if SQLITE_VERSION_NUMBER >= 3037000
  return sqlite3_changes64(connection);
#else
  return sqlite3_changes(connection);
#endif
}

void read_message(sqlite3 *connection, strat_callback_uint64_uint64_nothing receive) {
  const char *message = sqlite3_errmsg(connection);
  receive.call(receive.context, (uintptr_t)message, strlen(message));
}

void read_description(int32_t code, strat_callback_uint64_uint64_nothing receive) {
  const char *description = sqlite3_errstr(code);
  receive.call(receive.context, (uintptr_t)description, strlen(description));
}

query_input *new_input(void) { return calloc(1, sizeof(query_input)); }

void free_input(query_input *input) { free(input); }

int32_t bind_input(sqlite3_stmt *statement, int32_t index, query_input *input) {
  return sqlite3_bind_pointer(statement, index, input, INPUT_TYPE, NULL);
}

int32_t step_input(sqlite3_stmt *statement, query_input *input, strat_uint8_list bytes, int32_t *consumed) {
  input->pending = &bytes;
  int code = sqlite3_step(statement);
  *consumed = input->pending == NULL;
  input->pending = NULL;
  return code;
}

int32_t open_log(const char *path) {
#ifdef _WIN32
  int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
  if (!length) return -1;
  wchar_t *name = malloc(length * sizeof *name);
  if (!name) return -1;
  int descriptor = -1;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, name, length))
    descriptor = _wopen(name, _O_WRONLY | _O_CREAT | _O_APPEND | _O_NOINHERIT | _O_BINARY, _S_IREAD | _S_IWRITE);
  free(name);
#else
  int descriptor;
  do descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
  while (descriptor < 0 && errno == EINTR);
#endif
  return descriptor;
}

void close_log(int32_t log) {
#ifdef _WIN32
  _close(log);
#else
  close(log);
#endif
}

int64_t write_log_chunk(int32_t log, strat_uint8_list bytes) {
#ifdef _WIN32
  return _write(log, bytes.data, bytes.length > INT_MAX ? INT_MAX : (unsigned int)bytes.length);
#else
  ssize_t count;
  do count = write(log, bytes.data, bytes.length); while (count < 0 && errno == EINTR);
  return count;
#endif
}

bool read_log_clock(int64_t *seconds, int64_t *nanoseconds) {
#ifdef _WIN32
  LARGE_INTEGER counter, frequency;
  if (!QueryPerformanceFrequency(&frequency) || !QueryPerformanceCounter(&counter)) return false;
  *seconds = counter.QuadPart / frequency.QuadPart;
  *nanoseconds = counter.QuadPart % frequency.QuadPart * 1000000000 / frequency.QuadPart;
#else
  struct timespec now;
  if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return false;
  *seconds = now.tv_sec;
  *nanoseconds = now.tv_nsec;
#endif
  return true;
}
