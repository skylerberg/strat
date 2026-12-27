# The macOS sysroot

This directory lets `strat build --target macos-arm64` run on a system without
Apple's SDK. Name it in `STRAT_CFLAGS`:

```sh
STRAT_CFLAGS="-isysroot $PWD/tools/macos-sysroot" strat build --target macos-arm64 -C smoketest
```

`usr/include` holds the headers that the C of `standard.sqlite` and `strat/kv_stores`
includes, and those of `tools/strat-declarations/headers.h`, with which the
declarations of `standard` are compared. They come from the sources that Apple publishes for
macOS 26.1 at https://github.com/apple-oss-distributions, not from the SDK.
`import.sh` names the version of each source. It changes the headers: it resolves
the macros of Apple's build with `unifdef` and generates the headers that Apple's
scripts generate. Do not edit a header. Run `import.sh`, which needs `clang`,
`curl`, `python3`, and `unifdef`, after one of them includes another header.

Most of the headers are under the Apple Public Source License 2.0, which
`APPLE_LICENSE` holds. The others are under the license that each one states.

`usr/lib/libSystem.tbd` lists the functions and variables of `libSystem` that this
C and the C compiler's output refer to. A build that needs another one reports
that no library defines it: add its name to the list.

`usr/lib/libsqlite3.tbd` lists the SQLite symbols that `standard.sqlite`
imports. To build these bindings, copy the portable `sqlite3.h` into a
directory of its own and add the directory to `STRAT_CFLAGS` with `-I`.
The release script uses the header from the Linux build host.
