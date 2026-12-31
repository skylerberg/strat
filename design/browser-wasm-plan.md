# Browser WebAssembly

Build a Strat library for the browser with `strat build --target wasm32-browser`.
JavaScript owns the event loop. It instantiates the library once and calls
Strat functions from event handlers. Calls that can suspend return Promises. Each instance owns its
linear memory, allocator, hash seeds and runtime state.

A synchronous library can run without JavaScript Promise Integration. For example,
a page passes a byte array to a Strat image filter and displays the returned
bytes. JavaScript handles file selection, rendering and cancellation between
calls. An application can instantiate the same module in a worker for long
computations.

The [browser guide](../README.md#browser-libraries) covers deployment and
the supported API. The implementation includes the four phases below,
the Node test runner, application callbacks, timers, bounded Fetch and
cooperative tasks. The final sections describe the runtime decisions
for those extensions.

## Public interface

A package lists its browser entry points in `strat.toml`. This
manifest builds a library with one browser export.

```toml
[package]
name = "image"
strat = "0.1"

[browser]
exports = ["invert"]
```

A plain name denotes a public function in the root module. A qualified
name selects a static function or method on a type in `[browser].types`. The JavaScript name
is the Strat name. The browser build requires a nonempty list. Reject
duplicates, missing or private definitions, reserved runtime names and
unsupported signatures at build time. Reserve `main` for commands and `then` because the loader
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

Accept monomorphic exports with supported input and result types.
Reject generic or capability parameters, mutable non-handle parameters,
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
| `Float32`, `Float64` | `number` | Accept signed zero, subnormals, infinities and NaNs. Round binary32 to nearest with ties to even. NaN payloads may change. |

Applications can encode records and sums
with existing Strat libraries. A new general serialization format needs
evidence that explicit encoding is inadequate.

### Persistent handles

The [counter example](../README.md#persistent-browser-state) uses a public
opaque type. The compiler checks `Storable` against each type's inferred
properties. Method receivers precede explicit parameters in the adapter.
The raw export name includes the receiver, handle types and passing modes,
so an old loader cannot move a value into a method that now borrows it.

The runtime boxes each owned result. The loader stores its address in a
private per-instance `WeakMap` and returns a frozen object with a shared
prototype for its type. The map entry identifies the owner even for
zero-sized values, which have no allocation. A handle retains a numeric
offset across memory growth. It holds no view of linear memory.

Before entering Wasm the wrapper checks the receiver, all arguments
and every pair of potentially conflicting accesses. Validation failure
preserves every owner. After staging any copied inputs the wrapper marks
all moves together. The callee takes the contents through the existing
box operations. The wrapper publishes a fresh handle for each returned
owner, even if the allocator reuses an address.

The compiler roots a private drop adapter for each listed type. It runs
structural destruction and releases the box exactly once. A handle alone
does not require exposing the allocator to JavaScript. Development
builds with handles expose `strat_live_blocks` on the raw module to test
allocation balance. The public JS API omits the counter.

The invocation reserves one shared borrow per distinct read handle or
one exclusive borrow per mutable handle. Validation checks all aliases
and conflicts before staging. After staging, the wrapper commits borrows
and moves without running application code. The invocation releases its
borrows after its last join and result transfer, before public settlement.
Disposal requires exclusive access. Garbage collection does not call Wasm.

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
| Idle | Reserve the instance before validating arguments | Start a new root or resume a ready task |
| Running | One task owns execution, including synchronous callbacks | Save registers and park, or complete and release the reservation |
| Failed | Reject every invocation before entering Wasm | Create a fresh instance to recover |

Each public invocation owns its root task, input allocation, result,
console buffers, borrow set and Promise settlement. Each task owns its
group, shadow stack registers, pending operation and continuation. A
suspending import returns control only after the synchronous prefix of
the host operation finishes. The scheduler marks a ready task active
before resolving the JSPI continuation. It keeps the reservation across
the microtask gap until that task parks again or finishes.

An argument or admission failure affects only that attempted call. A
fatal failure stops dispatch, detaches all callable references, aborts
host operations and rejects every pending root with the first error.
Late events cannot resume Wasm. An already selected continuation owns
execution until the next safe boundary. No failure path calls a Wasm
destructor after invalidation.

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
blocking input, processes, signals, raw sockets, native filesystem access
and main-thread holds. Use `SystemError.Unsupported` only where the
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

`strat test --target wasm32-browser` reuses the `test_runs` binary
protocol and test discovery. Each Node worker instantiates a fresh
reactor for each member, runs its group setup and checks that the count
of live allocations returns to its initial value. The parent process
enforces time limits even when a synchronous loop blocks the worker.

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

## Application callbacks

An application import is a `foreign` or `foreign nonblocking` declaration from
`"strat_application"`. A package must declare foreign code and the call
must use `system.foreign_io`. The parser and checker use the existing
foreign binding. Its source string distinguishes the application from the
reserved `strat_browser` runtime module. Both use the existing library
calling convention. The application ABI adds an explicit length to each
borrowed byte list. The loader copies it before invoking the callback.

The import and export names in the raw module include the result and
parameter types. A stale loader cannot pass bytes to an adapter that now
expects a string. The linker lists only retained imports. The loader
validates the application's required functions before initialization.
The declaration generator uses the same names to type the `application`
field of the options object passed to `instantiate`. The host must honor Strat's capability semantics.
Imports cannot declare postconditions or receive references to mutable
Strat storage.

## Suspension and Fetch

The linker constructs a reverse call graph after folding. Direct call
relocations identify callees. An indirect call may reach any retained
table entry with its Wasm function type. Reachability from the suspending
imports determines which exports require `WebAssembly.promising` and a
Promise return type. This conservative analysis can also mark a call that
never suspends in a particular execution.

The loader checks for JSPI before instantiating a suspending module.
Blocking application imports receive a trailing AbortSignal. They can
return an immediate value or a Promise. On group cancellation they must
stop work and return a valid result promptly. The wrapper supplies an
already-aborted signal to a cancelled caller. It never invents a scalar
result. An uncooperative provider can delay a join. Unexpected rejection
fails the instance. An expected operation error returns to Strat as a
value.

The raw application import key puts `:async` immediately after the name
for the blocking form. Public Wasm exports that may suspend carry an
`:async` suffix. The loader checks these keys before initialization.
Suspending calls retain allocator dependencies through release optimization.
Resolution reaches the allocator when a live import can suspend. Only
such modules reserve an extra page after the initial shadow stack. The
loader switches to this guarded 64 KiB region for allocation and release.
The first task uses the initial stack. Subsequent tasks allocate stacks
on first execution and free them at completion. The initial range is
available as soon as its owner finishes, regardless of other roots.

The public call limit is 16, including synchronous calls made while
others are suspended. That bounds root stack capacity to 128 MiB and
leaves room for child tasks and the heap. This is an admission policy,
not a guarantee against allocation failure. The manual benchmark requests
1, 10 and 100 concurrent calls, records admissions and peak memory, and
repeats each burst to check page reuse.

`standard.browser.fetch` exposes the browser's same-origin GET operation.
It omits credentials and referrer information, forbids redirects and
counts decoded bytes as each chunk arrives. A timeout or cancellation
aborts the request. Each task owns its received chunks until Strat allocates
the exact length and copies the body. No typed memory view survives an
await. The API has no TLS identity, proxy, cookie jar or custom trust
anchor options. `standard.http.Client` continues to require sockets.

## Cooperative tasks

The motivating program joins two Fetch requests and consumes both
responses in Strat. The browser check runs this workload on a local
HTTP server. A second workload sends a value over a zero-capacity channel
while a sibling waits for it. Running each branch to completion in order
would deadlock.

The existing task lowering outlines the branches and captures their
environments. A browser task group queues those closures. On suspension
the scheduler saves the shadow stack pointer, lower bound and frame
pointer. JSPI holds the Wasm activation. Only one task runs Wasm at a time.
The scheduler restores the next task's globals before resolving its
suspending import. A child receives a separate stack from the instance
allocator when first scheduled. The scheduler frees it after the child
returns. A group joins only after all children finish. The parent keeps
its frames live throughout the join.

The ready queue runs in FIFO order. Dispatch uses microtasks and yields
via a reusable MessageChannel after 64 continuations, falling back to
a zero-delay timer. A drain resets the batch count. A suspended callback
with an immediate result does not schedule an empty drain. A wait records a wake ticket. A wake
invalidates earlier tickets and schedules one waiter or all waiters for
that key. A task can yield explicitly to the browser event loop. A group
cancellation wakes channel waiters and cancels pending timers and Fetch
requests, including those of nested groups. A task that holds a lock
releases it before its caller resumes. An empty ready queue with no
outstanding host events and a blocked root signals deadlock. Failure
abandons the instance and aborts outstanding host operations.

A worker can host a whole instance. Tasks within one instance do not
execute on parallel threads. The scheduler relies on JSPI for suspension
and has no CPS fallback. An application that needs to run on an engine
without JSPI can drive a synchronous instance from JavaScript events.

## Standard library host services

The installed [browser library](../standard/system/browser/) supplies the
JavaScript host services and factory options. Foreign imports in
`standard.system.browser` use the `web_` prefix. The `web_async_` prefix
marks suspending imports. The linker retains the imports reachable from
the selected exports.

The public capability names stay in `standard.browser`. The default
provider and its methods share one module, as required by Strat.
Host implementations live in domain directories. Each service assigns its
entry point to `host`. Call shared functions directly so the manifest
generator can follow their definitions. Shared queue, lifetime,
encoding and request helpers live at the root.

The [manifest](../standard/system/browser/services.txt) lists command
variants in declaration order. At link time the loader replaces references
such as `$$webglAction.Clear$$` with the numeric tag. Each file entry names
its exact host imports and consumers. Consumers precede dependencies.
The loader marks required files in one pass and emits them in reverse
order. The browser reads no library files at runtime.

Edit the public declaration and the host implementation together.
Name a synchronous service `web_<domain>_<capability>` and a suspending
service `web_async_<domain>_<capability>`. The [binding generator](../tools/wasm-check/bindings.mjs)
writes the regular provider methods after the `SystemBrowser` declaration.
Keep handwritten providers above that declaration for custom calling
conventions. A single byte list travels as storage and length. Other
arguments travel as encoded metadata. Handwrite providers that need
multiple byte lists or a custom record layout.
A service that retains bytes across suspension must first copy them out
of Wasm memory.

With the dependencies below installed, regenerate the provider and
manifest from the repository root. The browser runner checks both
without writing files.

```sh
NODE_PATH="$PWD/_build/browser-tools/node_modules" node tools/wasm-check/manifest.mjs --write
```

## Reproducing the checks

Build the [checkout compiler](../README.md#building-the-compiler).
Install the browser check dependencies in the worktree. Set `CHROME` to the Chrome or Chromium
executable if the system default is unavailable.

```sh
npm install --prefix _build/browser-tools --ignore-scripts --no-audit --no-fund typescript@5.9.3 ws@8.23.4
export NODE_PATH="$PWD/_build/browser-tools/node_modules"
export PATH="$NODE_PATH/.bin:$PATH"
node tools/wasm-check/browser.mjs _build/toolchain/bin/strat
node tools/wasm-check/benchmark.mjs _build/toolchain/bin/strat
```

The benchmark compares a scalar export with the same library plus one
operation. The image library includes scalar and bulk inversion. Sizes are bytes. Timings use the local JS engine. The bulk
workload inverts 32 one-MiB byte arrays. Initial and peak memory are in
64 KiB pages. Run it by hand when evaluating ABI or allocator changes.


The frame benchmark inverts the same 160 × 144 byte plane by pixel, row
and frame. It checks the output against JavaScript and measures the median
and p95 in microseconds over 21 frames after five warmups. A separate
instance counts staging allocations and staged input bytes for one frame.
Returned bytes count the byte arrays delivered to JavaScript. Scalar
results use registers. Pages describe the observed instance after that
frame. The counters exclude internal allocations in the Strat function.
