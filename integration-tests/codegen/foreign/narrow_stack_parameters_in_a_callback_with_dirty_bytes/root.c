#include "root.strat.h"

int64_t call_narrow_stack(
  strat_callback_uint8_int64_int64_int64_int64_int64_int64_int64_bool_uint8_int8_uint16_int16_uint32_int32_uint8_int64 check
) {
  int64_t plain = check.call(
    check.context,
    200, 1, 2, 3, 4, 5, 6, 7,
    true, 250, -100, 65000, -30000, 4000000000u, -2000000000, 201
  );
  if (plain != 1) return 0;
#if !defined(__APPLE__)
  typedef int64_t (*wide_fn)(
    void *,
    uint64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
    uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t
  );
  wide_fn dirty = (wide_fn)check.call;
  return dirty(
    check.context,
    0xAB00C8ull, 1, 2, 3, 4, 5, 6, 7,
    0x0101010101010101ull,
    0xFFFFFFFFFFFFFFFAull,
    0x000000000000009Cull,
    0xFFFFFFFFFFFFFDE8ull,
    0x0000000000008AD0ull,
    0xFFFFFFFFEE6B2800ull,
    0x0000000088CA6C00ull,
    0xDEADBEEFCAFE00C9ull
  );
#else
  return plain;
#endif
}
