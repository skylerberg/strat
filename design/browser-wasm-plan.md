# Browser WebAssembly

Build a Strat library for the browser with `strat build --target wasm32-browser`.
JavaScript owns the event loop. It instantiates the library once and calls
Strat functions synchronously from event handlers. Each instance owns its
linear memory, allocator, hash seeds and runtime state.

The first release supports a complete application of this form. For example,
a page passes a byte array to a Strat image filter and displays the returned
bytes. JavaScript handles file selection, rendering and cancellation between
calls. An application can instantiate the same module in a worker for long
computations.

The first implementation milestone is smaller. A page builds and loads a
library without `main`, calls one scalar export twice and checks both results.
Add the browser CI job with that milestone. Deliver the release after phases
1 through 4. The test runner and asynchronous APIs can follow independently.

## Public interface

A package lists its browser entry points in `strat.toml`. This proposed
manifest builds a library with one browser export.

```toml
[package]
name = "image"
strat = "0.1"

[browser]
exports = ["invert"]
```

Each name denotes a public function in the root module. The JavaScript name
is the Strat name. The browser build requires a nonempty list. Reject
duplicates, missing or private definitions, reserved runtime names and
unsupported signatures at build time. Reserve `then` because the loader
returns the API through a Promise. A browser build runs no `main`. Other
targets retain their existing entry points.

The build emits three files together. The example produces `image.wasm`,
`image.mjs` and `image.d.mts`. The declaration file uses the extension
for an ES module. The JavaScript module exports one asynchronous factory.

```js
import { instantiate } from "./image.mjs"

const image = await instantiate(await fetch("./image.wasm"))
const pixels = image.invert(new Uint8Array([0, 128, 255]))
```

Accept a successful `Response`, an `ArrayBuffer` or a compiled
`WebAssembly.Module`. Stream a response served as `application/wasm` when
streaming is available. Otherwise read the bytes once. Propagate compilation,
link and initialization failures. Retrying an instantiation after user code
has run could repeat effects.

Return a frozen object with only the selected functions. Keep the instance,
memory, initializer and allocation routines private to the loader. The
generated files form one versioned build product. The raw Wasm ABI is
internal. Applications must load the matching module from a trusted source.
The API protects callers from accidental misuse. JavaScript that controls
the raw instance can write linear memory and violate Strat invariants.

## Calls across the boundary

An export is a call site outside the prover. A function with
`requires index < items.length()` cannot assume that JavaScript supplied
an in-bounds index. Reject entry points with caller proof obligations.
Authors can expose a Strat wrapper that checks the index and calls the
original function on the branch where the proof holds.

Accept monomorphic free functions with supported input and result types.
Reject generic or capability parameters, refinements, mutable parameters,
escaping views, callbacks and conditional effects that require caller
evidence. Resolve ordinary declared capabilities at each root under the
existing grant and provider rules. Reject any unsatisfied requirement.
TypeScript declarations describe the interface. The loader checks actual
values on every call.

| Strat type | JavaScript type | Boundary rule |
|---|---|---|
| `Unit` result | `void` | Return no value |
| `Bool` | `boolean` | Encode false and true as 0 and 1 |
| Signed and unsigned integers through 32 bits | `number` | Require an integer in range and preserve signedness on return |
| `Int64`, `UInt64` | `bigint` | Check the range before conversion and restore unsigned results |
| `String` | `string` | Reject unpaired surrogates and preserve all Unicode scalar values, including an initial U+FEFF |
| `List[UInt8]` | `Uint8Array` | Copy exactly the supplied view, including its byte offset |

Begin with integers, booleans and `Unit` results. Add strings and byte
arrays in phase 3. Defer floats until the boundary specifies the treatment
of nonfinite values and rounding. Applications can encode records and sums
with existing Strat libraries. A new general serialization format needs
evidence that explicit encoding is inadequate.

### Ownership and memory growth

The adapter constructs ordinary Strat values using the existing calling
convention. An input can be borrowed for the call or consumed as an owned
copy. Every returned string or list must be owned. Neither side retains a
view into the other's storage.

1. Acquire the instance's invocation guard. Check arity and all arguments
   before entering Wasm. Encode strings as UTF-8. Reject shared or detached
   input buffers. Check each byte length and the sum against the ABI and
   allocator limits before narrowing to Wasm offsets.
2. Allocate one temporary region for all input bytes through the runtime
   allocator. The loader alone records its address and allocation size.
   Copy each input into the region and pass its offset and byte length as
   two `i32` values. Empty inputs require no allocation or dereference.
3. The adapter constructs each Strat value from a copy. It transfers owned
   inputs to the callee and drops borrowed inputs after the call.
   Check ranges with unsigned offsets and subtraction after checking the
   start against the memory length. An addition in `i32` can wrap.
4. For a variable-length result, the adapter calls a private synchronous
   host import with the result's address and length. The import copies the
   bytes or decodes UTF-8 strictly while the result is live. The adapter
   then drops the result normally. The loader returns the copy only after
   the adapter returns.
5. Release the temporary region on normal completion. On an escaping
   failure discard the instance. Never call a deallocator in a failed
   instance.

Read `memory.buffer` again after any operation that can grow memory.
[Memory growth can detach the previous buffer](https://developer.mozilla.org/en-US/docs/WebAssembly/Reference/JavaScript_interface/Memory/grow).
Keep views local to one copy. A future optimization can eliminate the
staging copy if measurements justify it and ownership remains explicit.

### Lifecycle and failure

| Instance state | Allowed operation | Transition |
|---|---|---|
| Initializing | The loader calls `_initialize` once | Success publishes the ready API. Failure rejects instantiation. |
| Ready | An exported call acquires the guard | Enter busy before inspecting arguments |
| Busy | The current invocation may call synchronous host imports | Normal completion or argument rejection before Wasm entry restores ready |
| Failed | Reject every invocation before entering Wasm | Create a fresh instance to recover |

Reject a nested call on a busy instance without changing the outer
invocation's state. A host callback can catch this rejection and finish.
Any exception that escapes through Wasm, including a host exception, a
Strat panic or a Wasm trap, permanently fails the instance. Drop references
to its memory and exports. Other instances remain usable.

The Wasm epilogue restores the stack and frame pointers on normal return.
An exception skips the epilogue and may interrupt an allocator update or
resource cleanup. Resetting the two pointers cannot restore those invariants.

Keep panic formatting in `backend.runtime.lower_failure_report`, where the
message, outcome and frames are available. Reuse `WasmTraceToken`,
`AppendTrace` and the trace table. Have the browser failure path pass the
formatted bytes to `strat_browser.fail` before the ordinary descriptor
write and exit path. The import copies the text and throws an `Error`.
Emit `unreachable` if it returns. A raw trap may have no Strat backtrace.
Preserve the original failure in that case. Stack exhaustion must be able
to trap without allocating another frame.

## Implementation sequence

### 1. Separate the Wasm machine from the host

Represent the backend system as `Posix(Posix) | Wasm(WasmHost)`. Start
with WASI as the only Wasm host. Add the browser host in phase 2. Keep
`wasm32-wasi` as the command target with its existing ABI and test protocol.

- In `backend.system` and `backend.target`, derive the machine, module
  container, filename extension and absence of a C toolchain from
  `Wasm(_)`. Apply the same distinction in the driver, foreign compilation,
  build refusals and runtime routine selection.
- Move page allocation, recycling and chunk mapping out of
  `backend.runtime.wasi` into the shared Wasm runtime. Share memory copies,
  single-threaded storage and lock behavior. Keep descriptor I/O, argument
  loading, command startup and process exit in the WASI implementation.
- Derive the linker stack bounds and the runtime's `StackBytes` from one
  definition. Keep the current 8 MiB reservation. In the Wasm prologue
  check that the frame, including trace storage, fits above the lower
  bound before subtracting its size or storing a frame. Check static
  layout arithmetic before narrowing. The engine's own call stack can
  exhaust independently.

Exit when existing WASI commands, test discovery, allocation and backtraces
still work. Exercise exact fit and overflow with a small stack in backend
tests. Check that overflow traps before any out-of-frame write.

### 2. Build and load a scalar reactor

Add `wasm32-browser` to target selection and the corresponding variant to
`standard.system.Target`, its well-known identities and target folding.
Keep the compiler buildable with the released compiler and its installed
standard library. Check the new target with the checkout's compiler and
standard library. Handle every exhaustive target match. Refuse unavailable
operations until their implementations land.

Resolve manifest names through existing package and definition lookup.
Add reactor roots to `specialization.entries.Entries` alongside programs
and tests. Carry the selected definitions through proof checking,
specialization, reachability, capability dispatch and call-path refusals.
Report an unavailable operation with a path from the affected export before
optimization. A public function outside the closure imposes no host
requirement. Only specialize shared capability dispatch when the selected
provider is valid for every incoming call.

In `program_closure`, remove the assumption that every entry set has one
main function. Generate a returning `_initialize` and an adapter for each
export. Initialize the existing runtime state and hash seeds once. Retain
the existing unused-seed path when no seed is read. When seeds are read, reuse
`standard.system.random.initialize_seed`. Its current implementation reads
`STRAT_SEED` before drawing random words. The browser has no process
environment. Make that lookup return `None` and supply the random word
operation from phase 4 in the same change. Apply the foreign binding
approval rule below before introducing this dependency. Emit neither
`_start` nor a call to `RunProgram` or `proc_exit`.

Pass named entry symbols through `backend.build` to the existing
`wasm_linker` export map. Derive the adapters, JavaScript signatures and
TypeScript declarations from the same validated signatures. Generate host
bindings from retained imports. Use existing backend imports for compiler
runtime operations. Preserve the frozen Core form.

Include target, profile, export selection and relevant signature changes
in build invalidation. Rebuild all affected artifacts together. An
incremental build after adding, deleting or changing an export must agree
with a clean build. Switching between WASI and the browser must never reuse
the other host's entry points or imports.

Exit when Node and a headless Chromium page served over local HTTP load the
generated files and call the scalar example twice. Test the invocation guard
and failure paths from the first working reactor. Inspect the linked imports
for WASI dependencies and compile a TypeScript consumer of the generated
module. Record the first size and timing measurements.

### 3. Transfer strings and bytes

Implement the ownership rules above. Emit staging and result routines only
when an export needs them. Build the image filter example through the public
CLI. The page must process successive inputs on one instance, retain the
first output across the second call and operate independently of another
instance.

Exit when the example runs in Chromium and focused tests cover empty
values, embedded NUL, supplementary characters, an initial U+FEFF, invalid
surrogates, sliced arrays, growth during allocation and growth inside the
callee. Check live allocation counts after repeated calls with the runtime's
existing accounting. A retained free page alone does not establish a leak.

### 4. Complete browser services and release the synchronous target

Use existing standard providers and capability grants. Share runtime host
operations with standard providers where they implement the same service.
Before adding a foreign declaration, establish how the existing foreign
interface represents its source, effects and calling convention. If a
required binding cannot be expressed, submit the minimal program, evidence
from the affected passes and the smallest proposed Core change for lead
approval. Do not introduce a parallel foreign interface.

| Service | Browser behavior |
|---|---|
| Console and debug output | Share a byte writer for stdout and stderr. Buffer each stream separately, decode split UTF-8 correctly and flush partial lines at the outer call boundary. |
| Randomness and seeds | Fill bytes with `crypto.getRandomValues`. Propagate failure if entropy is required and unavailable. |
| Wall clock | Convert `Date.now()` to an integer before multiplying by 1,000,000 in `bigint`. Check the signed 64-bit result. |
| Monotonic clock | Convert `performance.now()` to nonnegative integer nanoseconds. Preserve the clock's actual precision. |
| Environment | Report `Other` and `WebAssembly32`. Use one processor, an empty host name and process identifier zero, as on WASI. Return an optional time zone when available. |

Refuse calls that have no implementation on this target, including
blocking input, processes, signals, raw sockets, native filesystem access,
sleep and task scheduling. Use `SystemError.Unsupported` only where the
API admits that result and availability depends on the host. Never silently
grant access to browser storage, credentials or the DOM.

Exit when each service works under its existing grants, absent grants still
fail, and unused services introduce no imports. Verify equivalent refusals
in development and release builds. Document deployment, worker use, failure
recovery and the supported API before announcing the target.

## Verification and performance

Keep signature, diagnostic, lowering and linker assertions in the packages
that own them. Use the incremental suite for changes to stored dependencies.
Extend `tools/wasm-check` for generated JavaScript and Wasm interoperability.
Run a real browser smoke test in CI from phase 2 onward. Serve local fixtures
for streaming and fallback loading. No test depends on a public service.

Cover integer boundaries and wrong JS types, missing imports, failed
initialization, panics with source frames, raw traps, throwing imports,
reentrancy and calls after failure. Verify that a rejected argument leaves
the instance usable. Test that a failure in one instance leaves a second
instance usable. Keep WASI command and test coverage throughout.

After the first release, add `strat test --target wasm32-browser`. Reuse the `test_runs` binary
protocol and test discovery. Give Node a reactor entry point for running
a test group in a fresh instance. Preserve group setup, reporting, failure
isolation and time limits. Enforce time limits outside the executing
instance so a synchronous loop cannot block the timeout. Select the runner by target in place of the current
`is_wasi` flag. Until this runner exists, diagnose the unsupported
command explicitly.

Maintain manual benchmarks under `tools/`. Measure a scalar export, the
image filter and a panic-capable function in both profiles. Record raw and
compressed Wasm and JS bytes, compilation and initialization time, initial
pages, peak pages, scalar call overhead and bulk transfer throughput.
Separate compilation from instantiation by reusing a compiled module.
Compare a service's marginal cost by adding one use to the scalar example.

Omit the custom `name` section in browser release builds and retain it in
development. Verify that unreachable trace data disappears during linking
and that a reachable panic retains its source frames. A stack reservation
affects initial memory independently of download size. Revisit the default
only after measuring representative stack use. Use benchmark results to
set budgets before changing the default or introducing a zero-copy ABI.

## Later work

1. **Application capabilities.** Start with one synchronous consumer such
   as submitting a batch of drawing commands. Use Strat's existing
   capability declarations, providers and grants. Derive required imports
   and their types from the linked program. Reject missing bindings before
   initialization. Reserve the runtime namespace. Pass only copied values
   to application callbacks. State which host promises must be trusted and
   validate returned values before Strat relies on them.
2. **Suspension.** Keep JS-driven events as the portable baseline. Trial
   JavaScript Promise Integration with one timer. Track suspension through
   direct calls, indirect calls and capability dispatch. Wrap only affected
   imports and exports. Keep the instance busy until the Promise settles.
   Distinguish expected operation errors from escaping rejections. Reject
   unsupported hosts at instantiation when the module requires suspension.
   Test overlapping calls, rejection and resumption before adding more APIs.
3. **HTTP.** Prototype Fetch as an explicit capability. Define origin,
   credential, redirect, cancellation and response size policies. Enforce
   byte limits while reading. Compare the behavior with
   `standard.http.ClientOptions` before sharing the client interface.
   Reject unsupported trust anchors, identities, proxy settings and other
   options the browser cannot honor.
4. **Concurrency.** Require a program that needs multiple active Strat
   tasks before selecting a scheduler or a continuation representation.
   Specify ownership across suspension, cancellation, fairness, task-local
   storage and backtraces first. JSPI alone does not implement
   `concurrent`. A CPS transformation would require its own design and
   performance evaluation.
