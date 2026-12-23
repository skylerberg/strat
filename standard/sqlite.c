#include "sqlite.strat.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sqlite3.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define COLUMNS 32
#define INPUT_TYPE "strat_query_input"

struct query_input {
  uint8_t *bytes;
  uint64_t length;
  bool is_pending;
};

struct field {
  enum { NULL_FIELD, INTEGER_FIELD, BLOB_FIELD } kind;
  sqlite3_int64 integer;
  uint64_t start, length;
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
  (void)context, (void)count, (void)arguments, (void)error;
  int code = sqlite3_declare_vtab(connection,
      "CREATE TABLE x(c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10,c11,c12,c13,c14,c15,c16,c17,c18,c19,c20,"
      "c21,c22,c23,c24,c25,c26,c27,c28,c29,c30,c31,input HIDDEN)");
  if (code != SQLITE_OK) return code;
  *table = calloc(1, sizeof **table);
  return *table == NULL ? SQLITE_NOMEM : SQLITE_OK;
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

static bool read_uint64(struct rows_cursor *cursor, uint64_t *value) {
  if (cursor->length - cursor->offset < 8) return false;
  *value = 0;
  for (int index = 0; index < 8; index++) *value = *value << 8 | cursor->bytes[cursor->offset++];
  return true;
}

static int decode_row(struct rows_cursor *cursor) {
  int previous_width = cursor->width;
  cursor->width = 0;
  for (int column = 0; cursor->offset < cursor->length; column++) {
    uint8_t tag = cursor->bytes[cursor->offset++];
    if (tag == 0) {
      if (column == 0 || (previous_width != 0 && previous_width != column)) return SQLITE_MISMATCH;
      cursor->width = column;
      return SQLITE_OK;
    }
    if (column == COLUMNS) return SQLITE_MISMATCH;
    struct field *field = &cursor->fields[column];
    uint64_t number;
    if (tag == 1) {
      field->kind = NULL_FIELD;
    } else if (tag == 2) {
      if (!read_uint64(cursor, &number)) return SQLITE_MISMATCH;
      field->kind = INTEGER_FIELD;
      field->integer = (sqlite3_int64)number;
    } else if (tag == 3) {
      if (!read_uint64(cursor, &number) || number > cursor->length - cursor->offset) return SQLITE_MISMATCH;
      field->kind = BLOB_FIELD;
      field->start = cursor->offset;
      field->length = number;
      cursor->offset += number;
    } else {
      return SQLITE_MISMATCH;
    }
  }
  return SQLITE_MISMATCH;
}

static int advance(struct rows_cursor *cursor) {
  if (cursor->input != NULL) {
    if (!cursor->input->is_pending) return SQLITE_MISMATCH;
    free(cursor->bytes);
    cursor->bytes = cursor->input->bytes;
    cursor->length = cursor->input->length;
    cursor->offset = 0;
    *cursor->input = (struct query_input){ 0 };
  } else if (cursor->offset == cursor->length) {
    cursor->is_done = true;
    return SQLITE_OK;
  }
  return decode_row(cursor);
}

static int rows_filter(sqlite3_vtab_cursor *base, int plan, const char *plan_text, int count, sqlite3_value **values) {
  (void)plan, (void)plan_text;
  struct rows_cursor *cursor = (struct rows_cursor *)base;
  if (count != 1) return SQLITE_MISMATCH;
  free(cursor->bytes);
  *cursor = (struct rows_cursor){ .base = cursor->base, .input = sqlite3_value_pointer(values[0], INPUT_TYPE) };
  if (cursor->input == NULL) {
    if (sqlite3_value_type(values[0]) != SQLITE_BLOB) return SQLITE_MISMATCH;
    const void *bytes = sqlite3_value_blob(values[0]);
    cursor->length = (uint64_t)sqlite3_value_bytes(values[0]);
    if (cursor->length > 0) {
      cursor->bytes = malloc(cursor->length);
      if (cursor->bytes == NULL) return SQLITE_NOMEM;
      memcpy(cursor->bytes, bytes, cursor->length);
    }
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
  if (field->kind == NULL_FIELD) sqlite3_result_null(context);
  else if (field->kind == INTEGER_FIELD) sqlite3_result_int64(context, field->integer);
  else sqlite3_result_blob64(context, cursor->bytes + field->start, field->length, SQLITE_TRANSIENT);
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

static sqlite3 *configure(sqlite3 *connection, int *code, bool is_memory, bool is_restricted) {
  if (*code == SQLITE_OK && is_memory) {
    *code = sqlite3_exec(connection, "PRAGMA temp_store = MEMORY; PRAGMA foreign_keys = ON;", NULL, NULL, NULL);
  }
  if (*code == SQLITE_OK && is_restricted) *code = sqlite3_set_authorizer(connection, authorize, is_memory ? connection : NULL);
  if (*code == SQLITE_OK) *code = sqlite3_create_module(connection, "strat_rows", &rows_module, NULL);
  if (*code == SQLITE_OK) return connection;
  sqlite3_close_v2(connection);
  return NULL;
}

sqlite3 *open_file(strat_uint8_list path, bool is_read_only, int32_t *code) {
  sqlite3 *connection = NULL;
  int flags = is_read_only ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE;
  *code = sqlite3_open_v2((const char *)path.data, &connection, flags | SQLITE_OPEN_FULLMUTEX, NULL);
  return configure(connection, code, false, is_read_only);
}

sqlite3 *open_memory(int32_t *code) {
  sqlite3 *connection = NULL;
  int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_MEMORY | SQLITE_OPEN_FULLMUTEX;
  *code = sqlite3_open_v2(":memory:", &connection, flags, NULL);
  return configure(connection, code, true, true);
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

static uint64_t copy_bytes(strat_uint8_buffer *output, const void *bytes, uint64_t length) {
  if (length > 0 && length <= output->capacity) {
    memcpy(output->data, bytes, length);
    output->length = length;
  } else {
    output->length = 0;
  }
  return length;
}

static uint64_t read_column_bytes(sqlite3_stmt *statement, int32_t column, bool is_text, strat_uint8_buffer *output) {
  const void *bytes = is_text ? (const void *)sqlite3_column_text(statement, column) : sqlite3_column_blob(statement, column);
  if (bytes == NULL) {
    output->length = 0;
    return 0;
  }
  uint64_t length = (uint64_t)sqlite3_column_bytes(statement, column);
  return copy_bytes(output, bytes, length);
}

uint64_t read_text(sqlite3_stmt *statement, int32_t column, strat_uint8_buffer *output) {
  return read_column_bytes(statement, column, true, output);
}

uint64_t read_blob(sqlite3_stmt *statement, int32_t column, strat_uint8_buffer *output) {
  return read_column_bytes(statement, column, false, output);
}

int64_t count_changes(sqlite3 *connection) {
#if SQLITE_VERSION_NUMBER >= 3037000
  return sqlite3_changes64(connection);
#else
  return sqlite3_changes(connection);
#endif
}

uint64_t read_message(sqlite3 *connection, strat_uint8_buffer *output) {
  const char *message = sqlite3_errmsg(connection);
  return copy_bytes(output, message, strlen(message));
}

uint64_t read_description(int32_t code, strat_uint8_buffer *output) {
  const char *description = sqlite3_errstr(code);
  return copy_bytes(output, description, strlen(description));
}

query_input *new_input(void) { return calloc(1, sizeof(query_input)); }

void free_input(query_input *input) {
  free(input->bytes);
  free(input);
}

bool supply_input(query_input *input, strat_uint8_list bytes) {
  uint8_t *copied = malloc(bytes.length > 0 ? bytes.length : 1);
  if (copied == NULL) return false;
  if (bytes.length > 0) memcpy(copied, bytes.data, bytes.length);
  free(input->bytes);
  *input = (query_input){ .bytes = copied, .length = bytes.length, .is_pending = true };
  return true;
}

bool has_pending_input(query_input *input) { return input->is_pending; }

int32_t bind_input(sqlite3_stmt *statement, int32_t index, query_input *input) {
  return sqlite3_bind_pointer(statement, index, input, INPUT_TYPE, NULL);
}

int32_t open_log(strat_uint8_list path) {
  int descriptor;
  do descriptor = open((const char *)path.data, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
  while (descriptor < 0 && errno == EINTR);
  return descriptor;
}

void write_log(int32_t log, strat_uint8_list line) {
  uint64_t written = 0;
  while (written < line.length) {
    ssize_t count = write(log, line.data + written, line.length - written);
    if (count > 0) written += (uint64_t)count;
    else if (count == 0 || errno != EINTR) return;
  }
}

int64_t read_log_time(void) {
  struct timespec now;
  if (clock_gettime(CLOCK_MONOTONIC, &now) != 0 || now.tv_sec < 0) return -1;
  if (now.tv_sec > INT64_MAX / INT64_C(1000000000) - 1) return -1;
  return now.tv_sec * INT64_C(1000000000) + now.tv_nsec;
}
