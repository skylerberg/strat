let source =
  {|#define _GNU_SOURCE
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sqlite3.h>

extern void *truss_runtime_allocate(uint64_t size, uint64_t alignment);
extern void truss_runtime_blocking_begin(void);
extern void truss_runtime_blocking_end(void);

struct truss_sqlite_slot {
  void *pointer;
  uint32_t generation;
  uint32_t next_free;
};

struct truss_sqlite_table {
  struct truss_sqlite_slot *slots;
  uint32_t capacity;
  uint32_t count;
  uint32_t free_head;
};

static pthread_mutex_t truss_sqlite_lock = PTHREAD_MUTEX_INITIALIZER;
static struct truss_sqlite_table truss_sqlite_databases;
static struct truss_sqlite_table truss_sqlite_statements;

static uint64_t truss_sqlite_table_insert(struct truss_sqlite_table *table, void *pointer) {
  pthread_mutex_lock(&truss_sqlite_lock);
  uint32_t index;
  if (table->free_head != 0) {
    index = table->free_head - 1;
    table->free_head = table->slots[index].next_free;
  } else {
    if (table->count == table->capacity) {
      uint32_t next_capacity = table->capacity == 0 ? 16 : table->capacity * 2;
      if (next_capacity <= table->capacity) {
        pthread_mutex_unlock(&truss_sqlite_lock);
        return 0;
      }
      struct truss_sqlite_slot *grown =
          realloc(table->slots, (size_t)next_capacity * sizeof *grown);
      if (grown == NULL) {
        pthread_mutex_unlock(&truss_sqlite_lock);
        return 0;
      }
      table->slots = grown;
      table->capacity = next_capacity;
    }
    index = table->count++;
    table->slots[index].generation = 1;
  }
  table->slots[index].pointer = pointer;
  table->slots[index].next_free = 0;
  uint64_t handle = ((uint64_t)table->slots[index].generation << 32) | (uint64_t)(index + 1);
  pthread_mutex_unlock(&truss_sqlite_lock);
  return handle;
}

static void *truss_sqlite_table_lookup(const struct truss_sqlite_table *table, uint64_t handle) {
  uint32_t slot_id = (uint32_t)handle;
  uint32_t generation = (uint32_t)(handle >> 32);
  if (slot_id == 0 || generation == 0) return NULL;
  pthread_mutex_lock(&truss_sqlite_lock);
  uint32_t index = slot_id - 1;
  void *pointer = NULL;
  if (index < table->count && table->slots[index].generation == generation) {
    pointer = table->slots[index].pointer;
  }
  pthread_mutex_unlock(&truss_sqlite_lock);
  return pointer;
}

static void *truss_sqlite_table_remove(struct truss_sqlite_table *table, uint64_t handle) {
  uint32_t slot_id = (uint32_t)handle;
  uint32_t generation = (uint32_t)(handle >> 32);
  if (slot_id == 0 || generation == 0) return NULL;
  pthread_mutex_lock(&truss_sqlite_lock);
  uint32_t index = slot_id - 1;
  void *pointer = NULL;
  if (index < table->count && table->slots[index].generation == generation &&
      table->slots[index].pointer != NULL) {
    pointer = table->slots[index].pointer;
    table->slots[index].pointer = NULL;
    table->slots[index].generation += 1;
    if (table->slots[index].generation == 0) table->slots[index].generation = 1;
    table->slots[index].next_free = table->free_head;
    table->free_head = index + 1;
  }
  pthread_mutex_unlock(&truss_sqlite_lock);
  return pointer;
}

static sqlite3 *truss_sqlite_lookup_database(uint64_t handle) {
  return (sqlite3 *)truss_sqlite_table_lookup(&truss_sqlite_databases, handle);
}

static sqlite3_stmt *truss_sqlite_lookup_statement(uint64_t handle) {
  return (sqlite3_stmt *)truss_sqlite_table_lookup(&truss_sqlite_statements, handle);
}

static int truss_sqlite_ascii_equal_ci(const char *left, const char *right) {
  while (*left != '\0' && *right != '\0') {
    unsigned char a = (unsigned char)*left++;
    unsigned char b = (unsigned char)*right++;
    if (a >= 'A' && a <= 'Z') a = (unsigned char)(a + ('a' - 'A'));
    if (b >= 'A' && b <= 'Z') b = (unsigned char)(b + ('a' - 'A'));
    if (a != b) return 0;
  }
  return *left == '\0' && *right == '\0';
}

static int truss_sqlite_memory_authorizer(
    void *context, int action, const char *first, const char *second,
    const char *database_name, const char *trigger_name) {
  (void)context;
  (void)second;
  (void)database_name;
  (void)trigger_name;
  if (action == SQLITE_ATTACH) return SQLITE_DENY;
  if (action == SQLITE_PRAGMA && first != NULL &&
      truss_sqlite_ascii_equal_ci(first, "temp_store")) {
    return SQLITE_DENY;
  }
  return SQLITE_OK;
}

static int truss_sqlite_read_only_authorizer(
    void *context, int action, const char *first, const char *second,
    const char *database_name, const char *trigger_name) {
  (void)context;
  (void)first;
  (void)second;
  (void)database_name;
  (void)trigger_name;
  if (action == SQLITE_ATTACH) return SQLITE_DENY;
  return SQLITE_OK;
}

static char *truss_sqlite_copy_c_string(const uint8_t *bytes, uint64_t length) {
  if (length > (uint64_t)INT_MAX) return NULL;
  if (length > 0 && memchr(bytes, 0, (size_t)length) != NULL) return NULL;
  char *copy = malloc((size_t)length + 1);
  if (copy == NULL) return NULL;
  if (length > 0) memcpy(copy, bytes, (size_t)length);
  copy[length] = '\0';
  return copy;
}

static uint8_t *truss_sqlite_copy_bytes(const void *source, uint64_t length, uint64_t *out_length) {
  if (source == NULL || length == 0) {
    *out_length = 0;
    return NULL;
  }
  uint8_t *buffer = truss_runtime_allocate(length, 1);
  memcpy(buffer, source, (size_t)length);
  *out_length = length;
  return buffer;
}

static int32_t truss_sqlite_open_file(
    const uint8_t *path, uint64_t length, int flags, int read_only, uint64_t *out_handle) {
  *out_handle = 0;
  if (length == 0) return SQLITE_CANTOPEN;
  char *c_path = truss_sqlite_copy_c_string(path, length);
  if (c_path == NULL) return SQLITE_MISUSE;
  sqlite3 *database = NULL;
  truss_runtime_blocking_begin();
  int rc = sqlite3_open_v2(c_path, &database, flags, NULL);
  truss_runtime_blocking_end();
  free(c_path);
  if (rc != SQLITE_OK) {
    if (database != NULL) sqlite3_close_v2(database);
    return (int32_t)rc;
  }
  if (read_only) {
    rc = sqlite3_set_authorizer(database, truss_sqlite_read_only_authorizer, NULL);
    if (rc != SQLITE_OK) {
      sqlite3_close_v2(database);
      return (int32_t)rc;
    }
  }
  uint64_t handle = truss_sqlite_table_insert(&truss_sqlite_databases, database);
  if (handle == 0) {
    sqlite3_close_v2(database);
    return SQLITE_NOMEM;
  }
  *out_handle = handle;
  return SQLITE_OK;
}

int32_t truss_runtime_sqlite_open(const uint8_t *path, uint64_t length, uint64_t *out_handle) {
  return truss_sqlite_open_file(
      path, length, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, 0,
      out_handle);
}

int32_t truss_runtime_sqlite_open_read_only(
    const uint8_t *path, uint64_t length, uint64_t *out_handle) {
  return truss_sqlite_open_file(
      path, length, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, 1, out_handle);
}

int32_t truss_runtime_sqlite_open_memory(uint64_t *out_handle) {
  *out_handle = 0;
  sqlite3 *database = NULL;
  int rc = sqlite3_open_v2(
      ":memory:", &database,
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_MEMORY | SQLITE_OPEN_FULLMUTEX,
      NULL);
  if (rc != SQLITE_OK) {
    if (database != NULL) sqlite3_close_v2(database);
    return (int32_t)rc;
  }
  rc = sqlite3_exec(database, "PRAGMA temp_store = MEMORY; PRAGMA foreign_keys = ON;", NULL, NULL, NULL);
  if (rc != SQLITE_OK) {
    sqlite3_close_v2(database);
    return (int32_t)rc;
  }
  rc = sqlite3_set_authorizer(database, truss_sqlite_memory_authorizer, NULL);
  if (rc != SQLITE_OK) {
    sqlite3_close_v2(database);
    return (int32_t)rc;
  }
  uint64_t handle = truss_sqlite_table_insert(&truss_sqlite_databases, database);
  if (handle == 0) {
    sqlite3_close_v2(database);
    return SQLITE_NOMEM;
  }
  *out_handle = handle;
  return SQLITE_OK;
}

int32_t truss_runtime_sqlite_close(uint64_t database_handle) {
  sqlite3 *database = (sqlite3 *)truss_sqlite_table_remove(&truss_sqlite_databases, database_handle);
  if (database == NULL) return SQLITE_MISUSE;
  truss_runtime_blocking_begin();
  int rc = sqlite3_close_v2(database);
  truss_runtime_blocking_end();
  return (int32_t)rc;
}

int32_t truss_runtime_sqlite_busy_timeout(uint64_t database_handle, int32_t milliseconds) {
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  if (database == NULL) return SQLITE_MISUSE;
  return (int32_t)sqlite3_busy_timeout(database, (int)milliseconds);
}

int32_t truss_runtime_sqlite_exec(uint64_t database_handle, const uint8_t *sql, uint64_t length) {
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  if (database == NULL) return SQLITE_MISUSE;
  if (length == 0) return SQLITE_OK;
  char *c_sql = truss_sqlite_copy_c_string(sql, length);
  if (c_sql == NULL) return SQLITE_MISUSE;
  truss_runtime_blocking_begin();
  int rc = sqlite3_exec(database, c_sql, NULL, NULL, NULL);
  truss_runtime_blocking_end();
  free(c_sql);
  return (int32_t)rc;
}

int32_t truss_runtime_sqlite_prepare(
    uint64_t database_handle, const uint8_t *sql, uint64_t length, uint64_t *out_statement) {
  *out_statement = 0;
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  if (database == NULL) return SQLITE_MISUSE;
  if (length == 0) return SQLITE_MISUSE;
  if (length > (uint64_t)INT_MAX) return SQLITE_TOOBIG;
  if (memchr(sql, 0, (size_t)length) != NULL) return SQLITE_MISUSE;
  sqlite3_stmt *statement = NULL;
  const char *tail = NULL;
  truss_runtime_blocking_begin();
  int rc = sqlite3_prepare_v2(database, (const char *)sql, (int)length, &statement, &tail);
  truss_runtime_blocking_end();
  if (rc != SQLITE_OK) return (int32_t)rc;
  const char *end = (const char *)sql + (size_t)length;
  while (tail != NULL && tail < end &&
         (*tail == ' ' || *tail == '\t' || *tail == '\n' || *tail == '\r')) {
    tail++;
  }
  if (statement == NULL || (tail != NULL && tail < end)) {
    if (statement != NULL) sqlite3_finalize(statement);
    return SQLITE_MISUSE;
  }
  uint64_t handle = truss_sqlite_table_insert(&truss_sqlite_statements, statement);
  if (handle == 0) {
    sqlite3_finalize(statement);
    return SQLITE_NOMEM;
  }
  *out_statement = handle;
  return SQLITE_OK;
}

int32_t truss_runtime_sqlite_finalize(uint64_t statement_handle) {
  sqlite3_stmt *statement =
      (sqlite3_stmt *)truss_sqlite_table_remove(&truss_sqlite_statements, statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  return (int32_t)sqlite3_finalize(statement);
}

int32_t truss_runtime_sqlite_reset(uint64_t statement_handle) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  int rc = sqlite3_reset(statement);
  sqlite3_clear_bindings(statement);
  return (int32_t)rc;
}

int32_t truss_runtime_sqlite_step(uint64_t statement_handle) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  truss_runtime_blocking_begin();
  int rc = sqlite3_step(statement);
  truss_runtime_blocking_end();
  return (int32_t)rc;
}

int32_t truss_runtime_sqlite_bind_null(uint64_t statement_handle, int32_t index) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  return (int32_t)sqlite3_bind_null(statement, (int)index);
}

int32_t truss_runtime_sqlite_bind_int64(uint64_t statement_handle, int32_t index, int64_t value) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  return (int32_t)sqlite3_bind_int64(statement, (int)index, (sqlite3_int64)value);
}

int32_t truss_runtime_sqlite_bind_float64(uint64_t statement_handle, int32_t index, double value) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  return (int32_t)sqlite3_bind_double(statement, (int)index, value);
}

int32_t truss_runtime_sqlite_bind_text(
    uint64_t statement_handle, int32_t index, const uint8_t *bytes, uint64_t length) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  const char *pointer = length == 0 ? "" : (const char *)bytes;
  return (int32_t)sqlite3_bind_text64(
      statement, (int)index, pointer, (sqlite3_uint64)length, SQLITE_TRANSIENT, SQLITE_UTF8);
}

int32_t truss_runtime_sqlite_bind_blob(
    uint64_t statement_handle, int32_t index, const uint8_t *bytes, uint64_t length) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_MISUSE;
  const void *pointer = length == 0 ? "" : (const void *)bytes;
  return (int32_t)sqlite3_bind_blob64(
      statement, (int)index, pointer, (sqlite3_uint64)length, SQLITE_TRANSIENT);
}

int32_t truss_runtime_sqlite_column_count(uint64_t statement_handle) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return 0;
  return (int32_t)sqlite3_column_count(statement);
}

int32_t truss_runtime_sqlite_column_type(uint64_t statement_handle, int32_t index) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return SQLITE_NULL;
  return (int32_t)sqlite3_column_type(statement, (int)index);
}

int64_t truss_runtime_sqlite_column_int64(uint64_t statement_handle, int32_t index) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return 0;
  return (int64_t)sqlite3_column_int64(statement, (int)index);
}

double truss_runtime_sqlite_column_float64(uint64_t statement_handle, int32_t index) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) return 0.0;
  return sqlite3_column_double(statement, (int)index);
}

uint8_t *truss_runtime_sqlite_column_text(
    uint64_t statement_handle, int32_t index, uint64_t *out_length) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) {
    *out_length = 0;
    return NULL;
  }
  const unsigned char *text = sqlite3_column_text(statement, (int)index);
  int length = sqlite3_column_bytes(statement, (int)index);
  if (text == NULL || length <= 0) {
    *out_length = 0;
    return NULL;
  }
  return truss_sqlite_copy_bytes(text, (uint64_t)length, out_length);
}

uint8_t *truss_runtime_sqlite_column_blob(
    uint64_t statement_handle, int32_t index, uint64_t *out_length) {
  sqlite3_stmt *statement = truss_sqlite_lookup_statement(statement_handle);
  if (statement == NULL) {
    *out_length = 0;
    return NULL;
  }
  const void *blob = sqlite3_column_blob(statement, (int)index);
  int length = sqlite3_column_bytes(statement, (int)index);
  if (blob == NULL || length <= 0) {
    *out_length = 0;
    return NULL;
  }
  return truss_sqlite_copy_bytes(blob, (uint64_t)length, out_length);
}

int64_t truss_runtime_sqlite_changes(uint64_t database_handle) {
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  if (database == NULL) return 0;
#if SQLITE_VERSION_NUMBER >= 3037000
  return (int64_t)sqlite3_changes64(database);
#else
  return (int64_t)sqlite3_changes(database);
#endif
}

int64_t truss_runtime_sqlite_last_insert_rowid(uint64_t database_handle) {
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  if (database == NULL) return 0;
  return (int64_t)sqlite3_last_insert_rowid(database);
}

uint8_t *truss_runtime_sqlite_errmsg(
    uint64_t database_handle, int32_t code, uint64_t *out_length) {
  sqlite3 *database = truss_sqlite_lookup_database(database_handle);
  const char *message = (database != NULL && sqlite3_errcode(database) != SQLITE_OK)
                            ? sqlite3_errmsg(database)
                            : sqlite3_errstr((int)code);
  if (message == NULL) {
    *out_length = 0;
    return NULL;
  }
  return truss_sqlite_copy_bytes(message, (uint64_t)strlen(message), out_length);
}
|}
