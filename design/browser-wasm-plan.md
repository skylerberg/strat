# Browser WebAssembly Support Plan

This plan covers adding a browser WebAssembly target (`wasm32-browser`) on top of the existing `wasm32-wasi` code generator (`strat/backend/wasm`), module encoder (`strat/backend/wasm_module`), linker (`strat/backend/wasm_linker`), linear-memory runtime (`strat/backend/runtime`), and panic backtraces.

## Differences Between `wasm32-wasi` and Browser WebAssembly

| Aspect | `wasm32-wasi` | Browser WebAssembly |
|---|---|---|
| Host ABI | `wasi_snapshot_preview1` | Minimal JS host imports (`console`, `crypto`, `Date`/`performance`, `fetch`, user capabilities) |
| Lifecycle | Command (`_start` then `proc_exit`) | Reactor / library (`_initialize` once, followed by repeated calls to exported Strat functions) |
| Panics | Write to stderr and call `proc_exit(101)` | Pass formatted message and backtrace to JS host to throw an `Error`, then trap |
| Async / blocking | Synchronous `poll_oneoff` and `fd_read` | Main thread cannot block; `time.sleep`, `http`, and events require JSPI or CPS |
| Memory footprint | 8 MiB initial shadow stack | Smaller initial shadow stack (1 MiB) and compact release `.wasm` for network delivery |
| Packaging | Standalone `.wasm` | `.wasm` paired with generated ES module (`.mjs`) and TypeScript declarations (`.d.ts`) |

## Phase 1: `wasm32-browser` Target, Runtime, and Reactor Lifecycle

### System and Target
- Add `Browser` (`"wasm32-browser"`) to `strat/backend/system/root.strat`, `strat/backend/target/root.strat`, `strat/standard_library/well_known.strat`, and `standard.system.Target` in `standard/system.strat`.
- Add `LibraryName.BrowserHost` (`from "strat_browser"`) to `strat/core/foreign.strat` and `strat/backend/lowering/library_functions.strat`.
- Skip `BrowserHost` in `tools/strat-declarations` glibc version checks alongside `WasiInterface`.

### Shared Wasm Linear-Memory Runtime
- Extract the linear-memory page allocator (`take_pages`, `give_back_pages`, `map_chunk` over `GrowMemory`) from `strat/backend/runtime/wasi.strat` into a shared runtime module used by both `Wasi` and `Browser`.
- Add `strat/backend/runtime/browser.strat`:
  - Lower `_initialize` (a zero-argument void reactor entrypoint) to initialize hash seeds and static runtime state without calling `proc_exit`.
  - Route `services.lower_text_write` and `services.exit` in `strat/backend/runtime/services.strat` to minimal `"strat_browser"` imports:
    - `write(stream: i32, ptr: i32, len: i32)` for `console` and `debug.echo`.
    - `fail(ptr: i32, len: i32)` for `ReportFailure`, passing the formatted panic message and backtrace to JS before executing `unreachable`.
  - Reuse the existing `$fp` global, `WasmTraceToken` relocations, `trace_table`, and `AppendTrace` routines for browser panic backtraces.
  - Use a smaller default shadow stack for browser builds (1 MiB instead of 8 MiB), reflected in both `wasm_linker` and the `StackBytes` static object.

## Phase 2: Standard Library Browser Implementations

Add `Browser` arms to `match intrinsic.target()` in `standard/system/*` backed by `"strat_browser"` imports with no C dependencies:

- `standard.console`: `print`, `print_line`, and `print_error` call `write(1 | 2, ptr, len)` (line-buffered in the JS host shim to `console.log` and `console.error`).
- `standard.random`: `next()` calls `random_bytes(ptr, 8)` backed by `crypto.getRandomValues`.
- `standard.time`: `now()` calls `clock_now()` (`Date.now()` in nanoseconds); `monotonic()` calls `clock_monotonic()` (`performance.now()` in nanoseconds).
- `standard.environment`: `platform()` reports `OperatingSystem.Other`, `Architecture.WebAssembly32`, `processor_count` from `navigator.hardwareConcurrency || 1`, empty host name, and process identifier `0`; `local_zone()` reads `Intl.DateTimeFormat().resolvedOptions().timeZone`.
- Unsupported POSIX capabilities (`files`, `processes`, `signals`, raw `network` sockets, `terminals`): return `SystemError.Unsupported` or report call-path refusals before optimization.

## Phase 3: Exported Functions, JS Interop, and Generated ES Module Glue

### Exporting Strat Functions
- Support declaring exported entrypoints for browser builds (either via a manifest table in `strat.toml`, an explicit `export` annotation, or exporting `public fn` definitions of the root package).
- Wire exported roots through `strat/program_closure` into `wasm_linker`'s `exports` map alongside `memory` and `_initialize`.
- Emit thin ABI adapters for each exported function to bridge JS-compatible Wasm types (scalars plus `(ptr, len)` for `String`, `List[UInt8]`, and serialized records) to Strat's internal calling convention, plus `strat_alloc(bytes: i32) -> i32` and `strat_free(ptr: i32, bytes: i32)` for host-allocated buffers.

### Host-Provided Capabilities
- Allow Strat packages to declare JS-provided capabilities (DOM, Canvas, WebAudio, `localStorage`, application hooks) that lower to Wasm imports in a named module, passed into the JS loader's `instantiate(imports)` call. This preserves Strat's capability discipline across the JS boundary.

### Generated `.mjs` and `.d.ts` Artifacts
- Make `strat build --target wasm32-browser` emit `<name>.wasm`, `<name>.mjs`, and `<name>.d.ts`:
  - `<name>.mjs` exports `instantiate(source, imports)` using `WebAssembly.instantiateStreaming` (with `ArrayBuffer` fallback), supplies `"strat_browser"` runtime imports, invokes `_initialize()`, marshals `String` and `Uint8Array` via `TextEncoder`/`TextDecoder`, and converts `fail(ptr, len)` into a thrown JS `Error` carrying the Strat backtrace.
  - `<name>.d.ts` declares typed signatures for every exported Strat function and every required host capability import.

## Phase 4: Async Browser APIs (`time.sleep`, `fetch`, Events, and Concurrency)

### JavaScript Promise Integration (JSPI)
- Wrap async `"strat_browser"` imports (`sleep(ns)`, `http_fetch(...)`, `next_frame()`) with `new WebAssembly.Suspending(...)` in the generated `.mjs` glue and wrap async exported Strat functions with `WebAssembly.promising(...)`.
- Implement `SystemClock.sleep` on `Browser` via `setTimeout` Promises.
- Implement `standard.http` client requests on `Browser` via browser `fetch()`.

### Multi-Task Concurrency and Non-JSPI Fallback
- To support `concurrent { ... }` blocks and browsers without JSPI, implement state-machine/CPS lowering of suspending functions in `strat/backend/wasm/` (or target the WebAssembly Stack Switching proposal once broadly supported) paired with a single-threaded microtask scheduler in `standard/system/tasks.strat`.

## Phase 5: Bundle Size, CLI, and Testing

### Bundle Size
- Omit the custom `name` section in `--release` browser builds while keeping it in `--dev`.
- Rely on existing linker DCE to omit `trace_table` and trace routines when a module cannot panic.

### Testing and CI
- Support `strat test --target wasm32-browser` using Node.js with the generated browser host shim and the existing `test_runs` binary protocol.
- Add end-to-end tests in `tools/wasm-check/` covering exported functions, `String`/`Uint8Array` marshaling, JS-provided capabilities, `console`/`time`/`random`/`environment`, panic-to-`Error` with backtraces, and JSPI `sleep`/`fetch`.
- Optionally add a headless Chromium check in CI to validate `WebAssembly.instantiateStreaming`, JSPI, and DOM interop in a real browser engine.

## Open Design Decisions

1. **Export mechanism**: Declare browser exports in `strat.toml`, via a language-level `export` annotation, or by exporting all `public fn`s of the root package?
2. **Composite types across JS and Strat**: Marshal records and sum types via `standard.json` initially, or define a dedicated binary / WIT-style ABI?
3. **Async baseline**: Require JSPI (Chrome, Firefox, Edge, Node.js) for Phase 4 `sleep` and `fetch`, or prioritize CPS/state-machine lowering first for Safari compatibility?
4. **Target name**: `wasm32-browser` or `wasm32-web`?
