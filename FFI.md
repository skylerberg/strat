# Calling C from Strat

Foreign declarations bind C functions, constants, and types to Strat signatures.
The compiler does not verify foreign C code. Avoid FFI unless an application
cannot work without it.

## Foreign functions and constants

`from` names the header declaring the C symbol, and `= "c_name"` specifies the
C identifier when it differs from the Strat name:

```text
foreign fun cbrt(x: Float64) -> Float64 from "math.h"
  cost time O(1)

foreign fun absolute(value: Int32) -> Int32 = "abs" from "stdlib.h"

foreign val row: Int32 = "SQLITE_ROW" from "sqlite3.h"
```

The scheduler lets other tasks run while a foreign function blocks; write
`foreign nonblocking fun` for short functions that never wait.

A foreign function without `from` is defined in the module's *companion* C file
beside it (such as `sound/device.c` for `sound/device.strat`), which includes
the generated `device.strat.h` header so the C compiler checks signatures:

```text
foreign fun count_byte(bytes: List[UInt8], byte: UInt8) -> UInt64
  ensures result <= bytes.length()
```

```c
#include "device.strat.h"

uint64_t count_byte(strat_uint8_list bytes, uint8_t byte) {
  uint64_t count = 0;
  for (uint64_t index = 0; index < bytes.length; index++) {
    if (bytes.data[index] == byte) count++;
  }
  return count;
}
```

Use a companion C file for C macros, structs, variadic functions,
platform-specific declarations, and reading `errno` before returning.

The compiler rejects C constructors/destructors, thread-local variables,
`common` symbols, Linux `ifunc`s, and executable stacks in foreign code. Declare
file-private helpers `static`.

| Strat | In a companion | From a header |
|---|---|---|
| A number or `Bool` | The C type of the same width, `bool` | The same |
| `ref` number | A pointer | The same |
| `List` of numbers | `strat_uint8_list`, with `data` and `length` | A pointer to the elements |
| `ref List` of numbers | A pointer to a `strat_uint8_buffer`, whose elements C may change and whose `length` C may set up to `capacity` | A pointer to the elements |
| `c_string.CString` | `const char *` | The same |
| A function of numbers | A struct such as `strat_callback_int32_int32`, called as `f.call(f.context, x)` | |
| Foreign type | Its C type | The same |
| Result `Option` of a foreign type | Its C type, where `NULL` or a negative integer is `None` | The same |

Callers prove `requires`, while the compiler trusts `ensures`, `modifies`,
`cost`, and `can`. C must not retain a pointer received from Strat after it
returns (except a non-capturing function).

## Text

A companion receives text zero-copy via `text.bytes()` (`List[UInt8]`). C
functions expecting a null-terminated string take `c_string.CString`, which
guarantees a single trailing NUL byte:

```text
import standard.c_string

foreign fun measure(text: c_string.CString) -> UInt64 = "strlen" from "string.h"
```

`CString.from_text(text)` allocates a null-terminated copy, returning `None` if
`text` contains an interior NUL byte. To return text from C, fill a
`ref List[UInt8]` buffer and decode it with `String.from_utf8`.

## Foreign types

A foreign type is either a pointer to a quoted C type or an `Int32`/`Int64`
handle, with `released by` naming the C destructor called when Strat drops the
value:

```text
foreign type Statement: "sqlite3_stmt" from "sqlite3.h"
  released by "sqlite3_finalize"

foreign type Descriptor: Int32 from "unistd.h"
  released by "close"

foreign fun sqlite3_step(statement: ref Statement) -> Int32 from "sqlite3.h"
```

Foreign values are created only by C and are never `Copyable`. Pass one as
`ref` when C may mutate the underlying resource, or as `move` to transfer
ownership to C without running its destructor. A read-only foreign parameter
asserts that the C function is side-effect-free, thread-safe for concurrent
readers, and pure until the next `ref` call on that value—a guarantee the
prover relies on. Because Strat drops record fields in declaration order, wrap
dependent C resources in a single opaque record with the dependent resource
declared first.

## Structs

C structs have platform-dependent layouts and are not represented directly in
Strat. Keep them opaque behind a companion foreign type and expose accessors so
the C compiler resolves field layout from the system headers:

```text
foreign type FileStatus: "struct stat"
  released by "free_status"

foreign fun read_status(descriptor: Int32, error: ref Int32) -> Option[FileStatus]
  can system.foreign_io

foreign nonblocking fun read_size(status: FileStatus) -> Int64
```

```c
#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>

#include "status.strat.h"

struct stat *read_status(int32_t descriptor, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status != NULL && fstat(descriptor, status) == 0) return status;
  *error = errno;
  free(status);
  return NULL;
}

int64_t read_size(struct stat *status) { return status->st_size; }

void free_status(struct stat *status) { free(status); }
```

When returning only a few scalar values, pass `ref` parameters instead of
allocating an opaque struct.

## Effects, manifests, and tests

A foreign function with external side effects declares `can system.foreign_io`
(`import standard.system`). Because `system.foreign_io` cannot be faked, wrap it
in a custom capability that tests can `provide`, and implement that capability
in `main`. A foreign function may declare only `system.foreign_io`, `panic`,
and `run_forever`.

A package with foreign code lists its headers and linked libraries (including
macOS `.framework` names, which Linux and Windows builds skip) under `[foreign]`. Projects
explicitly approve foreign dependency packages under `[project]`:

```toml
[foreign]
"math.h" = ["m"]
"sqlite3.h" = ["sqlite3"]
"objc/message.h" = ["objc", "AppKit.framework"]
```

```toml
[project]
foreign = ["acme.sqlite"]
```

Windows x86-64 uses the Microsoft x64 calling convention at the C boundary.
Windows ARM64 uses the Windows ARM64 calling convention. The linker reads
COFF objects for the selected CPU, static archives and short import
objects. For a library named `example`, it searches directories supplied
by `-L` in `STRAT_CFLAGS` for `example.lib` and `libexample.a`. Windows
must be able to load each imported DLL when the executable starts.

Approval trusts the entire package: its C code is not confined by capability
grants, and a false `ensures` can invalidate proofs elsewhere.

For libraries outside the C compiler's default search path, pass include and
library directories via `STRAT_CFLAGS`:

```sh
export STRAT_CFLAGS="-I/opt/homebrew/include -L/opt/homebrew/lib"
```
