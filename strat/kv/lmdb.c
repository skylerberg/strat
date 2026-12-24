#include "lmdb.strat.h"

#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "vendor/lmdb.h"
#include "vendor/midl.c"
#include "vendor/mdb.c"

struct kv_lmdb_env {
  MDB_env *raw;
};

struct kv_lmdb_txn {
  MDB_txn *raw;
};

struct kv_lmdb_cursor {
  MDB_cursor *raw;
};

static uint64_t copy_bytes(strat_uint8_buffer *output, const void *bytes, uint64_t length) {
  if (length > 0 && length <= output->capacity) {
    memcpy(output->data, bytes, (size_t)length);
    output->length = length;
  } else {
    output->length = 0;
  }
  return length;
}

struct kv_lmdb_env *kv_lmdb_open(
  strat_uint8_list path,
  bool read_only,
  uint32_t max_dbs,
  uint32_t max_readers,
  uint64_t map_size,
  int32_t *code
) {
  MDB_env *env = NULL;
  int rc = mdb_env_create(&env);
  if (rc != MDB_SUCCESS) {
    *code = rc;
    return NULL;
  }
  rc = mdb_env_set_maxdbs(env, max_dbs);
  if (rc == MDB_SUCCESS) rc = mdb_env_set_maxreaders(env, max_readers);
  if (rc == MDB_SUCCESS) rc = mdb_env_set_mapsize(env, (size_t)map_size);
  unsigned int flags = MDB_NOSUBDIR | MDB_NOTLS;
  if (read_only) flags |= MDB_RDONLY;
  if (rc == MDB_SUCCESS) rc = mdb_env_open(env, (const char *)path.data, flags, 0644);
  if (rc != MDB_SUCCESS) {
    mdb_env_close(env);
    *code = rc;
    return NULL;
  }
  if (!read_only) {
    int dead = 0;
    mdb_reader_check(env, &dead);
  }
  struct kv_lmdb_env *wrapped = malloc(sizeof(*wrapped));
  if (wrapped == NULL) {
    mdb_env_close(env);
    *code = ENOMEM;
    return NULL;
  }
  wrapped->raw = env;
  *code = MDB_SUCCESS;
  return wrapped;
}

void kv_lmdb_close(struct kv_lmdb_env *env) {
  if (env != NULL) {
    mdb_env_close(env->raw);
    free(env);
  }
}

int32_t kv_lmdb_set_mapsize(struct kv_lmdb_env *env, uint64_t map_size) {
  return mdb_env_set_mapsize(env->raw, (size_t)map_size);
}

uint64_t kv_lmdb_get_mapsize(struct kv_lmdb_env *env) {
  MDB_envinfo info;
  if (mdb_env_info(env->raw, &info) != MDB_SUCCESS) return 0;
  return (uint64_t)info.me_mapsize;
}

struct kv_lmdb_txn *kv_lmdb_txn_begin(struct kv_lmdb_env *env, bool read_only, int32_t *code) {
  MDB_txn *txn = NULL;
  unsigned int flags = read_only ? MDB_RDONLY : 0;
  *code = mdb_txn_begin(env->raw, NULL, flags, &txn);
  if (*code != MDB_SUCCESS) return NULL;
  struct kv_lmdb_txn *wrapped = malloc(sizeof(*wrapped));
  if (wrapped == NULL) {
    mdb_txn_abort(txn);
    *code = ENOMEM;
    return NULL;
  }
  wrapped->raw = txn;
  return wrapped;
}

int32_t kv_lmdb_txn_commit(struct kv_lmdb_txn *txn) {
  int32_t rc = mdb_txn_commit(txn->raw);
  free(txn);
  return rc;
}

void kv_lmdb_txn_abort(struct kv_lmdb_txn *txn) {
  if (txn != NULL) {
    mdb_txn_abort(txn->raw);
    free(txn);
  }
}

int32_t kv_lmdb_dbi_open(struct kv_lmdb_txn *txn, strat_uint8_list name, bool create, uint32_t *dbi) {
  MDB_dbi handle = 0;
  unsigned int flags = create ? MDB_CREATE : 0;
  int rc = mdb_dbi_open(txn->raw, (const char *)name.data, flags, &handle);
  if (rc == MDB_SUCCESS) *dbi = handle;
  return rc;
}

static bool encode_key(strat_uint8_list key, MDB_val *out, uint8_t **allocated) {
  size_t total = (size_t)key.length + 1;
  uint8_t *buf = malloc(total);
  if (buf == NULL) return false;
  buf[0] = 1;
  if (key.length > 0) memcpy(buf + 1, key.data, (size_t)key.length);
  out->mv_size = total;
  out->mv_data = buf;
  *allocated = buf;
  return true;
}

int32_t kv_lmdb_get(struct kv_lmdb_txn *txn, uint32_t dbi, strat_uint8_list key, int32_t *found, uint64_t *value_len, strat_uint8_buffer *output) {
  MDB_val mkey = { 0 };
  uint8_t *kbuf = NULL;
  if (!encode_key(key, &mkey, &kbuf)) return ENOMEM;
  MDB_val mval = { 0 };
  int rc = mdb_get(txn->raw, dbi, &mkey, &mval);
  free(kbuf);
  if (rc == MDB_NOTFOUND) {
    *found = 0;
    *value_len = 0;
    output->length = 0;
    return MDB_SUCCESS;
  }
  if (rc != MDB_SUCCESS) return rc;
  *found = 1;
  *value_len = copy_bytes(output, mval.mv_data, (uint64_t)mval.mv_size);
  return MDB_SUCCESS;
}

int32_t kv_lmdb_contains(struct kv_lmdb_txn *txn, uint32_t dbi, strat_uint8_list key, int32_t *found) {
  MDB_val mkey = { 0 };
  uint8_t *kbuf = NULL;
  if (!encode_key(key, &mkey, &kbuf)) return ENOMEM;
  MDB_val mval = { 0 };
  int rc = mdb_get(txn->raw, dbi, &mkey, &mval);
  free(kbuf);
  if (rc == MDB_NOTFOUND) {
    *found = 0;
    return MDB_SUCCESS;
  }
  if (rc != MDB_SUCCESS) return rc;
  *found = 1;
  return MDB_SUCCESS;
}

int32_t kv_lmdb_put(struct kv_lmdb_txn *txn, uint32_t dbi, strat_uint8_list key, strat_uint8_list value) {
  MDB_val mkey = { 0 };
  uint8_t *kbuf = NULL;
  if (!encode_key(key, &mkey, &kbuf)) return ENOMEM;
  MDB_val mval = { .mv_size = (size_t)value.length, .mv_data = (void *)value.data };
  int rc = mdb_put(txn->raw, dbi, &mkey, &mval, 0);
  free(kbuf);
  return rc;
}

int32_t kv_lmdb_del(struct kv_lmdb_txn *txn, uint32_t dbi, strat_uint8_list key, int32_t *deleted) {
  MDB_val mkey = { 0 };
  uint8_t *kbuf = NULL;
  if (!encode_key(key, &mkey, &kbuf)) return ENOMEM;
  int rc = mdb_del(txn->raw, dbi, &mkey, NULL);
  free(kbuf);
  if (rc == MDB_NOTFOUND) {
    *deleted = 0;
    return MDB_SUCCESS;
  }
  if (rc != MDB_SUCCESS) return rc;
  *deleted = 1;
  return MDB_SUCCESS;
}

struct kv_lmdb_cursor *kv_lmdb_cursor_open(struct kv_lmdb_txn *txn, uint32_t dbi, int32_t *code) {
  MDB_cursor *cursor = NULL;
  *code = mdb_cursor_open(txn->raw, dbi, &cursor);
  if (*code != MDB_SUCCESS) return NULL;
  struct kv_lmdb_cursor *wrapped = malloc(sizeof(*wrapped));
  if (wrapped == NULL) {
    mdb_cursor_close(cursor);
    *code = ENOMEM;
    return NULL;
  }
  wrapped->raw = cursor;
  return wrapped;
}

void kv_lmdb_cursor_close(struct kv_lmdb_cursor *cursor) {
  if (cursor != NULL) {
    mdb_cursor_close(cursor->raw);
    free(cursor);
  }
}

int32_t kv_lmdb_cursor_seek(
  struct kv_lmdb_cursor *cursor,
  int32_t start_kind,
  strat_uint8_list start_key,
  int32_t *has_row,
  uint64_t *key_len,
  uint64_t *val_len
) {
  MDB_val mkey = { 0 };
  MDB_val mval = { 0 };
  int rc;
  if (start_kind == 0) {
    rc = mdb_cursor_get(cursor->raw, &mkey, &mval, MDB_FIRST);
  } else {
    uint8_t *kbuf = NULL;
    if (!encode_key(start_key, &mkey, &kbuf)) return ENOMEM;
    size_t target_len = mkey.mv_size;
    rc = mdb_cursor_get(cursor->raw, &mkey, &mval, MDB_SET_RANGE);
    if (rc == MDB_SUCCESS && start_kind == 2 && mkey.mv_size == target_len
        && memcmp(mkey.mv_data, kbuf, target_len) == 0) {
      rc = mdb_cursor_get(cursor->raw, &mkey, &mval, MDB_NEXT);
    }
    free(kbuf);
  }
  if (rc == MDB_NOTFOUND) {
    *has_row = 0;
    *key_len = 0;
    *val_len = 0;
    return MDB_SUCCESS;
  }
  if (rc != MDB_SUCCESS) return rc;
  *has_row = 1;
  *key_len = mkey.mv_size > 0 ? (uint64_t)(mkey.mv_size - 1) : 0;
  *val_len = (uint64_t)mval.mv_size;
  return MDB_SUCCESS;
}

int32_t kv_lmdb_cursor_next(struct kv_lmdb_cursor *cursor, int32_t *has_row, uint64_t *key_len, uint64_t *val_len) {
  MDB_val mkey = { 0 };
  MDB_val mval = { 0 };
  int rc = mdb_cursor_get(cursor->raw, &mkey, &mval, MDB_NEXT);
  if (rc == MDB_NOTFOUND) {
    *has_row = 0;
    *key_len = 0;
    *val_len = 0;
    return MDB_SUCCESS;
  }
  if (rc != MDB_SUCCESS) return rc;
  *has_row = 1;
  *key_len = mkey.mv_size > 0 ? (uint64_t)(mkey.mv_size - 1) : 0;
  *val_len = (uint64_t)mval.mv_size;
  return MDB_SUCCESS;
}

int32_t kv_lmdb_cursor_current(
  struct kv_lmdb_cursor *cursor,
  strat_uint8_buffer *key_out,
  strat_uint8_buffer *val_out
) {
  MDB_val mkey = { 0 };
  MDB_val mval = { 0 };
  int rc = mdb_cursor_get(cursor->raw, &mkey, &mval, MDB_GET_CURRENT);
  if (rc != MDB_SUCCESS) return rc;
  if (mkey.mv_size > 0) {
    copy_bytes(key_out, (const uint8_t *)mkey.mv_data + 1, (uint64_t)(mkey.mv_size - 1));
  } else {
    key_out->length = 0;
  }
  copy_bytes(val_out, mval.mv_data, (uint64_t)mval.mv_size);
  return MDB_SUCCESS;
}

int32_t kv_lmdb_copy(struct kv_lmdb_env *env, strat_uint8_list destination_path) {
  return mdb_env_copy2(env->raw, (const char *)destination_path.data, MDB_CP_COMPACT);
}

uint64_t kv_lmdb_strerror(int32_t code, strat_uint8_buffer *output) {
  const char *message = mdb_strerror(code);
  return copy_bytes(output, message, strlen(message));
}
