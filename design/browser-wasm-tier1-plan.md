# Browser WebAssembly Tier 1

This proposal extends the [browser reactor](browser-wasm-plan.md) with
floating-point values, suspending application imports and overlapping
invocations. The [browser guide](../README.md#browser-libraries) describes
the shipped interface. Each PR builds on the previous one and leaves a
shippable target.

| PR | Deliverable | Gate |
|---|---|---|
| 1 | Scalar parity for exports and application imports | Both directions agree on types, validation and numeric conversions |
| 2 | Suspending application imports | A callback can suspend and resume under the existing instance-wide guard |
| 3 | Independent invocations on one instance | Interleaved calls, structured tasks, handle ownership and failure isolation pass together |

Keep native and WASI semantics, the released bootstrap compiler, Core and
the language syntax unchanged. Keep the existing names of synchronous
imports and exports. Deploy the generated Wasm, ES module and declarations
as one build. The raw module remains private to a trusted loader.

## The behavior we want

An editor can load a document while another document handles a keystroke.
Two readers can await independent results for one document. An operation
holding `mut self` retains exclusive access through suspension. A call that
needs that same document must fail immediately while the borrow is live.

```js
const pending = first.refresh()
second.insert("a")
const other = second.refresh()
await Promise.all([pending, other])
```

This example assumes that both refresh operations reach suspension.
JavaScript remains single-threaded. Synchronous exports still return
synchronously. Only exports that may suspend return Promises. An unrelated
call can enter while the scheduler has parked the previous invocation.
An import that calls an export directly on the same JS stack is reentrant.

For a responsive UI on **one** document, split the request from the state
change. Capture a request ID and owned inputs, release the document, await
the operation, then apply the result if the ID is still current. A cancel
button cannot call `cancel(mut self)` on a document already borrowed by
`refresh(mut self)`. Use a separate controller or a host cancellation
signal. This distinction is part of the public API.

## PR 1. One scalar ABI

Use the existing Strat primitives and Wasm scalar representations. Define
the supported browser scalar set and its conversions once at a layer shared
by the relevant consumers. The checker validates the declared direction
and mode. Lowering uses the checked types. The JS and TypeScript generators
derive their signatures and conversions from that same vocabulary.

| Strat value | Wasm | JavaScript input | JavaScript output |
|---|---|---|---|
| `Bool` | `i32` | Require a boolean and encode 0 or 1 | Boolean |
| `Int8`, `Int16`, `Int32` | `i32` | Require an integer in range | Sign-extend to a JS number |
| `UInt8`, `UInt16`, `UInt32` | `i32` | Require an integer in range | Interpret the low bits as unsigned |
| `Int64`, `UInt64` | `i64` | Require an in-range bigint | Restore the declared signedness |
| `Float32` | `f32` | Require a number and round once to binary32 | Exact widening to a JS number |
| `Float64` | `f64` | Require a number | JS number |
| `Unit` result | No result | Require `undefined` from a callback | `undefined` |

Check the JS type before any conversion. Reject coercible objects, strings
and boxed numbers. Preserve the existing zero upper bits for narrow integer
inputs to Strat. In particular, `Int8(-1)` enters Strat as the low eight
bits set. Audit both application arguments and results where the current
foreign lowering promotes narrow integers.

Accept signed zeros, subnormals, infinities and NaNs. Binary32 uses nearest
with ties to even. Overflow may produce infinity and underflow may produce
signed zero. The Wasm conversion supplies the rounding. Use `Math.fround`
as the JS test oracle. Preserve NaN classification. The
[Wasm JS API](https://webassembly.github.io/spec/js-api/index.html#conversions)
does not guarantee NaN payloads across the boundary. Transfer bits as
integers when the payload matters.

The existing rules for owned strings, copied byte arrays and handles on
exports continue to apply. Application imports accept scalars and
read-only `List[UInt8]` parameters. They return a scalar or `Unit`.
No handles, mutable buffers, arbitrary records, `Character` or borrowed
results cross an application import.

### Compiler changes

- [Specialization](../strat/specialization/entries.strat) admits the two
  float primitives. [Export lowering](../strat/backend/lowering/entries.strat)
  uses `numbers.numeric_of` and `Numeric.scalar()` for both parameters and
  results. Narrow the result to the existing `scalar_functions.NumberScalar`
  where required. The backend has `Float32` and `Float64` variants.
- [Foreign classification](../strat/core/foreign.strat) currently excludes
  `Bool` from library numbers. Give the existing classifier the application
  context needed to admit booleans without changing the set of C library
  numbers. Use the same classification in
  [declaration checks](../strat/type_checker/records.strat) and
  [library lowering](../strat/backend/lowering/library_functions.strat).
  Preserve the generic foreign and C calling conventions.
- Extend the generated checks in [browser.strat](../strat/program_build/browser.strat).
  Keep specialized wrappers. Emit only the helpers a module uses. Map both
  floats to TypeScript `number`. Retain range checks for integers even in
  modules that accept nonfinite floats.

### Acceptance

Test exports and callbacks in both directions. Cover integer bounds,
negative narrow equality, boolean rejection of numbers, signed zero with
`Object.is`, NaN with `Number.isNaN`, both infinities and the smallest
binary32 subnormal. Check the largest finite binary32 value, overflow,
underflow and halfway cases with even and odd low significand bits.
Invalid export arguments leave the instance usable. An invalid callback
result fails the instance. Compile a strict TypeScript consumer and run
the existing native, WASI and browser ABI checks.

## PR 2. Suspending application imports

Use the existing foreign forms. The first declaration below is synchronous.
The second permits suspension. Both require unconditional
`system.foreign_io`, retain foreign-package approval, and reject
postconditions. Application code can wrap either in a capability provider.

```text
foreign nonblocking fn draw(commands: List[UInt8]) -> UInt32 from "strat_application"
  can system.foreign_io

foreign fn lookup(key: UInt32) -> Float64 from "strat_application"
  can system.foreign_io
```

### Import identity and reachability

Use one encoder and one checked decoder for application import names.

```text
draw:UInt32:Bytes
lookup:async:Float64:UInt32
```

The decoder returns the JS name, foreign form, result and ordered
parameters. Only the field following the name can mark suspension.
Reject malformed descriptors and conflicting declarations under one JS
name, including different suspension modes. Keep parameter names out of
the ABI. Check a stale loader against the linked signatures before
initialization. A change in transitive suspension can change an export's
Promise contract even when its Strat signature stays the same. Include
that contract in the loader/module compatibility check. After computing
reachability and before encoding, append `:async` to
each suspending public function's raw export key. The loader derives the
same key from the linked bindings. Key lookup must fail in both directions
when an edit changes suspension. Keep JS names and internal runtime
exports unchanged. Regenerate existing suspending libraries and their
loaders together when adopting the new ABI.

Use a single predicate over import module and name. It recognizes existing
suspending runtime operations and blocking application imports. Apply it to
both the early exit and the reverse graph in
[wasm_linker](../strat/backend/wasm_linker/root.strat). Follow direct calls
and every compatible retained indirect table entry, including capability
dispatch. A reachable suspending import makes the export potentially
suspending in both profiles. An immediate callback result does not alter
the Promise contract. Initialization, allocation, release and handle drop
must remain synchronous. Reject a build that violates that invariant.

Treat the blocking form as JSPI suspension on this target. Audit the
native blocking hooks and argument promotions in library lowering. A
browser callback must never park a native worker or require a native
scheduler. Keep [host service generation](../strat/backend/system/browser.strat)
and [the Wasm test runner](../strat/test_runs/wasm.strat) consistent with
the linked requirements. A module whose only suspending import is an
application callback needs JSPI even when it uses no timers or tasks.

### JS callback contract

For a suspending import with result `T`, generate a callback accepting
its normal JS arguments followed by an `AbortSignal`. The callback may
return `T` or `globalThis.Promise<T>`. Keep synchronous callbacks unchanged.
For a new suspending `Unit` import use `undefined | Promise<undefined>`.
Check actual results at runtime, including synchronous `void` callbacks
for which TypeScript permits a function returning a value.

1. Validate required bindings and JSPI support during instantiation.
   Read each application property once. Reject missing functions before
   running `_initialize`.
2. Copy byte arguments into fresh JS storage. No callback receives a
   view into the instance's memory.
3. While the calling task owns execution, invoke the callback. Its
   synchronous prefix and any getters invoked before the import returns
   cannot enter the instance. A synchronous import returning a Promise is invalid.
4. Use `WebAssembly.Suspending` and the existing suspension path. Normalize
   immediate and asynchronous results through the same validation. Promise
   handlers report completion to the scheduler. Only the scheduler can
   resume Wasm. Use `WebAssembly.promising` for affected exports.
5. A thrown exception, rejection or invalid return fails the instance.
   Translate ordinary application errors into declared results in the
   provider. Release all references to completed operations.

Keep the instance-wide guard through settlement in PR 2. Test a
synchronous callback trying to reenter, the synchronous prefix of an
async callback doing the same, and a second call during suspension.
All three must be refused until PR 3 changes the last case.

### Cancellation is cooperative

A host Promise has no generic cancellation result. Never synthesize zero,
false or NaN to resume a cancelled scalar call. Use a per-operation
`AbortController`. On group cancellation abort the signal once. The
provider must stop external work and promptly fulfill with a valid
application-defined result. A provider receiving an already-aborted signal
must perform no external effects and return that result immediately.
A `Unit` operation can complete cancellation with `undefined`.

The Strat capability wrapper checks `tasks.is_cancelled()` before starting
work and after a blocking call, and reports cancellation using its public
result type. A host implementation that uses Fetch must translate its
expected abort rejection before returning to the loader. The scheduler
waits for the provider to acknowledge cancellation before joining the
group. An uncooperative host can delay a join. Document this host obligation.
Failure of the entire instance has different semantics and never waits for
a provider.

### Acceptance

Test a module whose only import is a suspending application callback.
Test immediate values, deferred fulfillment, rejection, wrong result
types, cancellation before invocation and during a wait, and retained
byte copies after memory growth. Verify direct, indirect and capability
calls, plus an unrelated synchronous export. Switch a declaration between
the two forms in one database. Compare with clean builds, require stale
pairs to fail, and remove the last suspending import to verify that a
synchronous module works without JSPI.

## PR 3. Interleaved invocations

An invocation is one public call from JavaScript. Each invocation owns a
root task. Each spawned task belongs to one invocation and one task group.
All tasks on the instance share one [scheduler](../strat/backend/system/scheduler.strat)
and one linear memory.

| Owner | State and lifetime |
|---|---|
| Instance | Initialization or failure status, private Wasm references, handle registry, pending invocations and scheduler |
| Scheduler | Active task, ready queue, locks, wait queues, wake tickets and pending host events |
| Invocation | Root task, borrowed handles, staging allocation, return value, entry status, console buffers and public Promise settlement |
| Task | Invocation, group, saved stack registers, stack allocation, continuation, pending host operation and its received data |
| Group | Parent, children, cancellation state and join waiter |

Keep wake tickets, queues and locks shared wherever tasks can communicate
through shared values. Associate each prepared child with its parent task.
An independent invocation must never consume another task's prepared
closure. Use these ownership boundaries to place fields with their consumers.
Pass a function only the values it needs. No compiler-wide context or
second task scheduler is required.

### Execution ownership

Replace `busy` with the scheduler's active task. The instance separately
records initialization and terminal failure. There is no independent
`running` flag. An execution reservation includes validation and handoff,
even when a Wasm frame is absent from the JS stack.

| Transition | Action |
|---|---|
| Idle instance accepts a call | Reserve execution for its new root before inspecting arguments |
| Running to suspended | Save registers and install the continuation and event or waiter before relinquishing execution |
| Suspended to ready | Accept the first wake for the current wait and enqueue the task exactly once |
| Ready to running | Reserve execution, restore registers, then start the task or resolve the Promise awaited by JSPI |
| Running to completed | Consume the result, finish cleanup, release execution and settle once |
| Any live state to failed | Run the terminal failure procedure once for the entire instance |

A saved continuation must identify the particular wait. A late completion
from a previous wait cannot wake a task a second time. Mark a task active
**before** resolving its suspension Promise. Its reservation lasts until
the next suspension or completion. Resolution schedules a resumption.
It does not imply that Wasm has already run. The same rule covers the
gap between Wasm return and the fulfillment handler of a promising export.

Do not run application code or dispatch other tasks between releasing a
reservation and returning the pending Promise to JSPI. A callback's
synchronous prefix remains protected. Once the import has parked and
returned, an event handler may enter the instance. An invocation that calls
a suspending export can therefore call an independent synchronous export
on the following JS statement if the first call has parked.

Use one FIFO queue for ready continuations and child starts. Schedule at
most one drain at a time. A synchronous export needs an immediate answer,
so it may enter a free instance directly. Reject entry while execution is
reserved. Never queue a synchronous API call behind another call. A new
async call follows the same admission rules and starts immediately when
admitted. Preserve synchronous exceptions for admission failures.

Yield to the browser task queue periodically under sustained ready work.
Use a bounded batch of dispatches and a browser task between batches.
Measure a starting batch of 64 resumptions. This bounds scheduler work
per turn and places no limit on overall progress. The scheduler cannot
preempt a long synchronous Wasm computation. Keep `tasks.suspend()` as an
explicit yield and recommend a worker for CPU-intensive work.

### A two-call trace

1. Call A borrows document X exclusively. Its root uses the initial stack.
   A reaches a deferred application import and parks.
2. Call B touches document Y. It acquires another stack, stages its input,
   starts Fetch and parks. The instance now has two pending invocations.
3. A third call reading X fails validation. Neither A nor B changes state.
4. B's network event completes first. The scheduler restores B, resumes
   Wasm, copies the result and completes B. X is still locked.
5. A's callback fulfills. A resumes on its original stack, finishes and
   releases X. An immediately chained JS handler can now use X.

Repeat the test in the opposite order. The initial stack becomes reusable
as soon as its owner completes, even when another invocation remains
suspended on a different stack.

### Transactional handle access

Keep the private, per-instance handle registry. Extend each state with
a reader count and an exclusive-borrow flag only in modules that can
overlap calls. Compare handle identities, including zero-sized handles.
Never compare raw addresses to infer aliasing.

| Requested access | Live, unborrowed | Live, readers present | Exclusive | Disposed |
|---|---|---|---|---|
| Read | Acquire shared | Acquire shared | Conflict | Reject |
| Mut | Acquire exclusive | Conflict | Conflict | Reject |
| Own | Consume | Conflict | Conflict | Reject |
| Dispose | Drop once | Conflict | Conflict | No-op |

Use the following order for every receiver, free-function argument and
static-function argument.

1. Reject a failed instance or reentry. Reserve execution before inspecting
   values. Validate arity, scalar ranges, text, buffers, handle brands,
   instance identity and liveness.
2. Group accesses by handle identity. Repeated reads acquire one shared
   borrow per invocation. Reject repeated access involving `Mut` or `Own`
   with `TypeError('Aliased Strat handle')`. A mutable argument does not
   invalidate repeated reads of a different handle.
3. Check the complete access set against outstanding borrows. Report
   `Error('Handle is already borrowed')` for any conflict, including
   disposal. No lock or owner changes during these checks.
4. Prepare JS inputs and obtain the invocation stack and staging buffer.
   Complete all copies. Register the invocation's cleanup obligations.
   Any recoverable rejection here must unwind its own resources only.
5. Commit borrows and moves together immediately before the target call.
   No application code can run during commit. A move invalidates the
   original handle immediately, including when the callee later suspends.
6. Retain borrows while children run and through every suspension.
   After the last join, copy results, free temporary storage, restore or
   release the stack and finish host output. Publish fresh handles for
   owned returns. Release borrows once before returning to JavaScript or
   settling the public Promise. An exhausted reader count clears the
   shared borrow.

An unrelated top-level invocation cannot release another call's borrows.
Use the invocation's access set as its release list. If an exceptional
pre-entry path acquired any reservations, release exactly those. A
consumed handle stays disposed. Its replacement has a new identity even
when the allocator reuses the address.

A live handle's `dispose()` acquires execution just like a synchronous
export. It checks conflicts, reserves a safe stack, marks the handle
disposed and calls its drop adapter once. Disposal on a failed instance
or an already-consumed handle remains a no-op. Reentry on a live instance
throws `Error('Reentrant Strat call')`. A rejected disposal leaves the
handle usable. A `using` scope must outlive all calls borrowing its handle.
A pending borrow does not imply deferred disposal.

Keep the current pre-entry validation guarantee. Once an allocator,
adapter or drop routine has entered Wasm, a trap or unexpected exception
can leave runtime state inconsistent. It fails the instance even if
ownership transfer has yet to occur. A simple `entered` flag cannot serve
as both the allocation boundary and the ownership commit point.

### Stacks and memory

Use the existing checked Wasm stack convention. A live task owns a
disjoint range and the triple `stack_pointer`, `frame_pointer`,
`stack_limit`. A suspended task retains that entire range. Borrowed places
and captured parent frames must keep stable addresses until the last
child finishes.

- Give the initial range to one task at a time. Record its owner separately
  from the currently active task. Allocate additional stacks on first
  execution through the existing instance allocator. Start each with
  `sp = base + size`, `fp = 0` and `floor = base`.
- Check alignment, unsigned address arithmetic and representability of the
  exclusive upper bound before setting globals. Preserve all three
  registers on every switch. Never free the stack currently in use.
- First verify whether the existing allocator can run below a saved
  initial stack pointer. Audit all reachable allocation, release, failure
  and trace paths in both profiles. Require non-suspending calls, a
  demonstrated bound on their stack use, an enforced guard and restoration
  of the saved registers. Test near exhaustion. A guard alone proves no
  headroom.
- If that bound cannot be established, give the allocator a dedicated
  guarded region in the module's initial layout for overlapping builds.
  Derive its size from measured and checked frame requirements. Reserve
  it before the first suspension. Allocating it on the first contested
  entry would itself require a safe stack. Run release on a different
  stack before returning a finished task's range to the allocator.
- Begin with the existing `wasm_module.stack_bytes` and page recycling.
  The current reservation is 8 MiB per live stack. One hundred suspended
  calls could reserve 800 MiB before accounting for heap and engine
  stacks. Do not add a JS stack cache. Measure before changing the default.
- Enforce a documented admission budget for additional top-level stacks.
  Derive the default from the measurements below before shipping. Check
  it before entering Wasm and reject excess calls with `RangeError`.
  Do not count a suspended stack as free. Leave capacity for internal
  task progress. Never silently skip a required child or fabricate its
  result. The current allocator traps on exhaustion. Treat that as fatal.

Store staging address and size on the invocation. The synchronous return
imports write to the current invocation. Its completion handler captures
that invocation directly. It must never read a mutable global `active`
to discover whose Promise completed. Keep Fetch chunks, length, abort
controller and host text on the requesting task. Partition console buffers
by invocation and stream. Flush partial lines on completion or panic.
Reacquire memory views after allocation, growth or resumption.

### Compiler and linker ordering

[program_build](../strat/program_build/root.strat) supplies release roots to
`LiveProgram.of` before the Wasm linker computes final suspension. Adding
allocator exports only after linking is too late.

1. Treat a suspending import as an implicit dependency on stack support.
   Use the same import predicate as PR 2. Before release elimination,
   conservatively retain allocator entry points for browser programs
   whose lowered functions can import a suspending operation. Preserve
   existing requirements for staged inputs and structured tasks.
2. At link time follow the dependencies of requested exports first.
   When resolution first reaches a suspending import, add required
   allocator symbols to the worklist before folding and numbering. The
   development path uses the same rule. Keep candidate retention separate
   from final exports so dead imports cannot force scheduler code into a
   synchronous library.
3. Export the three mutable stack globals and allocator routines for
   overlapping modules, even with no tasks or buffers. Expose the task
   table only for child dispatch. Confirm allocator and drop calls cannot
   suspend. Pass final bindings forward to the loader and declarations.
4. Verify all of this for a scalar-only async callback, a timer-only
   export, Fetch, task groups and a module whose last async edge disappears
   during optimization. Preserve the direct path for synchronous modules.
   Do not maintain parallel reachability analyses for JS and TypeScript.

### Failure, cancellation and deadlock

Keep a registry of pending invocations. Each owns its public settlement
functions independently of its root task's current JSPI continuation.
A callback can reject before the parent reaches a join or while another
task is running. No failure path may assume a particular `root.reject`
exists.

| Event | Effect |
|---|---|
| Invalid argument, alias, borrow conflict or pre-entry admission failure | Reject only the attempted call and release its reservation |
| Expected host operation error | Resume the caller with the declared Strat result |
| Group cancellation | Notify affected descendants, wake cancellable waits and join all children |
| Panic, trap, invalid host result or escaping host exception | Fail the whole instance |
| Late event after failure or settlement | Observe it and discard it without touching Wasm |

Retain existing structured cancellation. The immediate group's cancellation
controls whether it accepts new tasks. Ancestor cancellation propagates to
blocking operations. A nested group must still initialize the outputs of
its fixed branches. A waiting lock acquisition must respect the original
lock protocol. Never bypass a lock to complete cancellation.

The first fatal error wins. Mark the instance failed before running abort
handlers. Invalidate queued work, detach callable references, prevent
dispatch and abort all registered host operations. Abort listeners can
run synchronously and throw. Preserve the original error and continue
cleanup. Reject every outstanding public Promise exactly once and throw
the same cause to a failing synchronous caller. Never enter Wasm for
destruction, deallocation or resumption after failure. Release JS
references to handles, queues, stacks, buffers and continuations. Observe
late Promise rejections so they cannot become unhandled rejections.

An empty queue with no active execution is normal when there is no work.
Report deadlock only when live tasks cannot progress, no continuations
are queued or reserved and no registered external event can wake them.
Check quiescence across the instance. A task awaiting a host Promise
counts as pending external work. No public API promises to detect a
cycle hidden inside application JavaScript.

### Acceptance

Use manually controlled Promises and local HTTP fixtures. Avoid timing
thresholds and arbitrary delays in correctness tests.

- Hold a mutable borrow of A during suspension. Mutate, read and dispose
  independent handles. Refuse reading, mutating, consuming or disposing A.
  Test two shared invocations in a separate case after the writer releases
  A. Release the readers in reverse order and verify the writer remains
  excluded until both finish.
- Fail validation on a later argument after earlier mutable and consuming
  arguments. Verify every original owner remains usable. Include receiver
  aliasing, repeated reads, distinct zero-sized handles, consumed arguments
  and disposal attempted during a synchronous callback.
- Start three calls with different input bytes and results. Complete them
  out of order. Force memory growth between suspension and completion.
  Interleave a synchronous call. Check isolated strings, bytes, console
  output, handles and staging allocations.
- Exercise the gap between selecting a continuation and its actual
  resumption. A queued microtask cannot steal the reserved registers.
  Overlap two root groups with channels, nested joins, locks and timers.
  Cancel one group and verify unrelated work completes. Verify a browser
  timer fires under sustained cooperative work.
- Panic in a synchronous call while two others are suspended. Repeat with
  a child panic, trap, invalid host result and rejected callback. Confirm
  one failure per pending call, inert late events, no further Wasm entry
  and harmless disposal. Verify ordinary validation failures remain local.
- Check exact stack fit, one-byte overflow, admission exhaustion, initial
  stack reuse before other roots finish, and repeated allocation and
  release. After successful calls and handle disposal, compare live blocks
  with the baseline. After fatal failure, check instance invalidation
  without calling the counter.

### Code generation and compatibility

Keep synchronous modules on their existing direct path. A synchronous
module with handles needs intra-call alias checks and the reentry guard,
but has no outstanding borrows between calls. Generate persistent borrow
tracking only when handles and overlapping entry coexist. A module with
suspension but no child tasks needs entry scheduling and stack switches
without task groups, channels or a task table. Share the execution and
failure logic across these cases.

## Verification and release

Use package tests for classification, diagnostics, ABI encoding, lowering
and linker reachability. Extend the [browser checks](../tools/wasm-check/browser.mjs)
and [handle checks](../tools/wasm-check/handles.mjs) for generated modules.
Keep headless Chromium, Node, strict TypeScript and a no-JSPI path in CI.
Test both development and release builds. Keep existing synchronous callback
reentry tests. Replace the blanket refusal of calls during suspension only
in PR 3, with the precise admission and conflict cases above.

Exercise incremental edits forward and backward. Change one callback's
form, a scalar width, a receiver mode, the last async dependency and a
capability provider. Compare rebuilt modules' behavior, import and export
sets, and TypeScript assignability with clean builds. Verify the released
compiler still builds the checkout and that native and WASI foreign calls
retain their ABI.

Extend the [manual benchmark](../tools/wasm-check/benchmark.mjs) before
enabling interleaving. Compare synchronous scalars, handles, callback
round trips and buffer throughput against the same base compiler and
engine. Report raw and compressed sizes, startup time, stack allocation
latency, peak pages and reuse after repeated bursts of 1, 10 and 100
suspended calls. Record admission failures instead of forcing allocation
past a safe limit. Separate reserved linear memory from live allocations.
Publish the measurements, chosen admission budget and allocator stack
evidence in PR 3. Investigate regressions on the synchronous path before
merging.

Update the browser guide with each shipped contract. Keep nested callback
reentry, concurrent CPU execution within one instance, a CPS fallback,
automatic finalization and arbitrary cancellation of a top-level call
outside this proposal.
