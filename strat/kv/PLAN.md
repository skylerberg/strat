# Replace LMDB with the Strat copy-on-write store

Make `cow` the compiler's default database and remove LMDB and the remaining C
code in [kv_stores](../kv_stores/). Keep the public [KV interface](root.strat),
the memory backend, both durability modes and the released compiler bootstrap.
Keep LMDB available for comparison until the replacement passes every gate.

## 1. Measure the gap

On `liquid` (Linux x86-64, ext4), build the compiler and
[benchmark](../../tools/kv/bench/) in release mode. Compare both backends at
the same revision. Give each backend its own `STRAT_DATABASE` directory and
export its own `standard.db` with the compiler under test. The
[driver](../driver/code_database.strat) can otherwise reuse an incompatible
database or clone.

Run the benchmark's `run` command for both durability modes. Record load, open
and read, first and repeated lookups, prefix scans, body and signature edits,
clone time, file size and writer throughput on shared and separate databases.
The first lookup batch follows a load, so it does not measure cold disk I/O.

Also time a clean compiler build and repeated incremental checks after a body
edit and a signature edit. Use the same source revisions and edit sequence for
both backends. Restore the initial database before each sequence. Verify that
both compilers produce the same diagnostics.

Record the commands, revision and raw results. Alternate backend order across
repeated runs. Report median times and throughput and the 95th percentile of
individual edit latencies. Measure run-to-run variation before setting a
tolerance for noise. Profile the largest gaps first.

## 2. Close one measured gap at a time

Land each change with its proofs and focused tests. Rerun the affected
measurements after each change. Stop optimizing once the performance gate
passes. The following changes are candidates, in order of increasing scope.

- **Checksums.** Keep CRC32C verification on every page read. If checksums
  dominate, accelerate [standard.checksum](../../standard/checksum.strat).
  Check CPU features before dispatch and test both paths against the portable
  implementation.
- **Page decoding.** If decoding or allocation dominates, search sorted slots
  directly in a 4 KiB page. Pass inline values to the existing `read_value`
  callback. Reuse the partition search in [standard.list](../../standard/list.strat).
  Derive the inline limit from the space for two complete cells, including
  keys, slots and headers. Test the 510-byte key limit and the first value
  that spills. Bump the [layout version](superblock.strat) for format changes.
- **File I/O.** Start with positioned reads and writes. Move locking, cloning
  and durable flushes into the standard library as needed to retire the C
  wrappers. Preserve timeouts, short I/O handling and the buffered clone
  fallback. Add mapped reads only if profiling still identifies reads as a
  bottleneck.

A mapped read needs a stable file length for the snapshot. Under the lock,
validate the latest committed extent against the file length and refresh a
short mapping before following any root. Test growth by a second process.
No view may outlive its owner, cross a remap or observe page reuse. Keep
positioned reads if the implementation cannot enforce these conditions.

Keep the existing lock protocol, overflow chains and free list unless a
measurement justifies a separate design. The shared-database throughput test
runs writers only. A change to reader locking needs a mixed workload.

Release any new compiler or standard-library support before compiler packages
depend on it. Add only the primitives required by the change being measured.

## 3. Verify and switch

Require these properties throughout the work.

- **Safety.** Prove termination and panic freedom for page and tree operations.
  Reject malformed pages with `Corrupt` before using invalid offsets or counts.
  Preserve recovery from one torn superblock. Check traversal bounds, cycles
  and disjointness of live and reusable pages. Include malformed inputs with
  valid checksums.
- **Cost.** Prove zero allocations for in-page search and inline value access
  excluding caller code, logarithmic key comparisons and a bound on pages
  allocated and written per transaction. Account for overflow and free-list
  pages.
- **Atomicity.** Write data and free lists, synchronize, publish the alternate
  superblock, then synchronize again according to the durability mode. Inject
  failures at each boundary. Reopening must yield one complete commit.
- **Performance.** Repeat the full comparison from step 1. Require latency
  and throughput parity or better on every workload within the recorded
  tolerance. Report file size separately. Keep LMDB if any gap remains.

Run the KV and file-store package tests, including backend conformance, and
the benchmark's `stress` command. Run differential fuzzing against the memory
model when explicitly authorized. Exercise changed system calls on macOS and
Linux. Record the results before switching the default.

Switch the default in a separate PR. Export a fresh `standard.db` with
`cow`. Verify fresh workspaces, clones and rejection of incompatible formats.
Run the incremental suite with `STRAT_COMPILER` set to the checkout's release
build. Require CI to bootstrap the compiler and pass with the new default.

After that PR passes, remove LMDB, its vendor tree, the remaining C wrappers
and unused foreign build declarations. Update backend selection, tests,
benchmarks, sysroot imports and documentation. Keep `memory` available for
tests and differential checks. Repeat the bootstrap and incremental checks
after removal.
