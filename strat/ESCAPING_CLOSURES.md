# Escaping closures

A function can return a closure that owns its environment. A collection
can hold several closures created at the same source location. Each
closure keeps its own state until its owner drops it.

This proposal extends [one-shot closures](ONE_SHOT_CLOSURES.md).
The [guide](../GUIDE.md) describes the shipped language. The examples
below show the proposed behavior.

```text
fn deliver(message: own String) -> fn once() -> String {
  fn() own message { own message }
}

fn make_adder(delta: Int64) -> fn(Int64) -> Int64 {
  fn(x) own delta { integers.wrapping_add(x, delta) }
}

fn make_counter(start: Int64) -> (fn() -> Int64 modifies captures) {
  var current = start
  fn() own current {
    current = integers.wrapping_add(current, 1)
    current
  }
}
```

The arithmetic examples use modular addition from
`standard.numbers.integers`. Two calls to a counter created at zero
return one and two. A second counter created at zero still starts at
zero. Moving the first counter preserves its current value.

## Implementation status

The compiler supports owned one-shot and repeatable environments,
including [nested jobs](../integration-tests/codegen/escaping/nested_owner.strat)
and [independent counters](../integration-tests/codegen/escaping/parallel_counters.strat).
The [guide](../GUIDE.md) describes the rules for callers.

The backend transfers the fields of a heap one-shot environment into
invocation locals and frees the block at entry. Existing drop paths
then release the remaining fields on exit. A repeatable call borrows
the fields in place. The [callback benchmark](../tools/closure_benchmark.strat)
exercises mapping, filtering and stable sorting. Both multiplicities
use three words. A borrowed lambda temporary without owned fields
requires no destruction. A read-only callback parameter can be captured
by value in a fully borrowed environment while retaining its loans.

The prover charges a symbolic block size for the payload, as it does
for an indirect variant. This supports allocation counts and detection
of a nonzero byte cost. A target-specific numeric byte equality needs
additional layout facts.

A [returned callback can update a cell](../integration-tests/codegen/escaping/returned_update.strat).
Storable closures (`storable fn(...)` and `storable fn once(...)`) satisfy
`Storable` so jobs and read-only handlers can be stored in `Cell`, `Shared`,
and `Channel`, as tested in
[storable_channel_job.strat](../integration-tests/codegen/escaping/storable_channel_job.strat)
and [storable_shared_router.strat](../integration-tests/codegen/escaping/storable_shared_router.strat).
Unqualified `fn` and `fn once` remain non-`Storable` ([opaque relay](../integration-tests/ownership/once/types.unsatisfied_bound-opaque_job.strat)).

## Decisions

1. Keep `fn`, `fn once`, `own` and `modifies`. A function signature
   specifies invocation. The capture clause specifies acquisition.
   Neither specifies an allocation strategy.
2. Give each environment with owned fields one owner. Moving a function
   transfers destruction responsibility. A read parameter borrows the
   function. Calling a repeatable function leaves the owner in place.
3. Permit escape from the creating activation only when every runtime
   capture is owned and every dependency carried by those values
   remains valid at the destination. A named function or a lambda with
   no runtime captures needs no environment.
4. Preserve the current one-shot interpretation of an explicit `own`
   clause when the context supplies no multiplicity. A repeatable
   requirement permits owned captures under the stricter body rules
   below. This keeps an inferred binding affine across edits to its body.
5. Keep ordinary ownership and task transfer separate. A local list can
   carry loans. A channel can retain a message after the sender exits.
   Enable each operation only when the compiler can establish its
   lifetime and access requirements.

### Invocation

| Expected function | Captures | Check the body with | Result |
|---|---|---|---|
| Unspecified | No owned captures | Existing borrow rules | Repeatable |
| Unspecified | Any owned capture | Owned locals | One-shot |
| Repeatable | Any | Persistent environment fields and existing borrowed captures | Repeatable |
| One-shot | Any owned capture | Owned locals | One-shot |
| One-shot | No owned captures | Existing borrow rules | Repeatable converted to one-shot |

A return type, a parameter type or a binding annotation can supply the
requirement. A binding inferred earlier keeps its multiplicity. Preserve
the generic body's choice through specialization. Do not retry a failed
repeatable body as a one-shot body.

```text
let read: fn() -> UInt64 = fn() own items { items.length() }
let first = read()
let second = read()
```

Creation uses the same demand as an owned argument. A `Plain` binding
copies. A non-plain binding moves even when the body never reads it.
Reinitializing the outer binding has no effect on the captured value.

A repeatable invocation borrows its owned fields in place. A nonassignable
field permits reads. An assignable field permits mutation under exclusive
access. Require every field to remain initialized. Reject moves out of
persistent fields, including partial moves, consuming calls and moves
into nested lambdas. Permit ordinary replacement of initialized fields
with the usual drop of the old value. A stored one-shot callback can
be inspected. Invoking it would consume the field.

A one-shot invocation transfers owned fields to invocation locals. Keep
the existing move paths, partial drops and callee evaluation order.
A one-shot body can return a carried view whose referent survives the
call. Reject a result borrowing storage that the call destroys.

For the initial repeatable implementation, reject results borrowing
private owned storage. Preserve existing result loans from borrowed
captures and carried views. A later extension can lend private storage
once indirect calls can tie the loan to the owner through every move,
conversion and drop. This restriction also keeps a converted temporary
from lending storage past its destruction.

### Mutation and proof

Record `modifies captures` for a repeatable closure that can write a
private field or invoke a captured mutating callback. Preserve existing
rules for borrowed captures. Track the effect while checking writes,
including projections, mutable arguments, nested lambdas and forwarding.
[Capture resolution](type_checker/locals.strat) currently preserves
`Owned` when it sees a write. Keep acquisition and the function's
mutation effect independent.

Give private mutable storage an identity in the existing ownership
flow. A move transfers the identity. A borrow, projection or conversion
retains it. A join preserves all possible aliases. Distinguish two live
instances of a site when proven disjoint. Otherwise assume overlap.
Expand [invocation effects](ownership_kernel/kernel.strat) for that
storage even when the only field is an integer with no carried loans.
A shared reference to the function can alias another reference.
Reject overlapping mutable invocations, reentrant access and conflicting
task accesses. Keep sequential calls legal.

[Proof of a lambda](prover/lowering/lambdas.strat) must cover every
invocation. At entry assume only facts valid for every reachable state
of mutable fields. Initially forget the initializer's value and retain
type invariants. Require preservation of those invariants on every
return. Do not prove a second increment safe from the original
initializer. Keep facts about immutable captures. A private write
leaves facts about a reinitialized outer binding intact.
[Mutable capture analysis](prover/mutable_captures.strat) must still
invalidate facts about external places changed by a captured callback.

### Function properties and compatibility

| Type after repeatable ownership ships | Plain | Copyable | Invocation |
|---|---|---|---|
| `fn(...)` | No | No | Borrow |
| `(fn(...) modifies captures)` | No | No | Borrow and activate mutation effects |
| `fn once(...)` | No | No | Consume |

A single erased type can hold a unique resource. Its signature gives
a generic consumer no evidence that the resource can be duplicated.
Apply the same properties to named functions after coercion and to
aggregate fields. A named declaration can supply a fresh value at
each use. Preserve ordinary read arguments and repeated invocation.

This is a source and ABI break for repeatable functions. Before release,
inventory implicit copies, explicit copies, generic bounds, record
updates, collection operations and conversions across the compiler,
standard library and tools. Classify each use as a borrow, a transfer
or a genuine need for two owners. Check router insertion, lookup and
removal with a noncopyable value. Prefer borrowing for lookup.

Prepare source changes that both the installed release and the new
compiler accept. Stage a compatibility release if necessary. Do not
ship the property switch until the released compiler can bootstrap the
checkout and the resulting compiler can build the migrated sources.
If independent owners are essential, reopen the language decision
before switching properties. Sharing a unique resource changes its
destruction time and aliasing obligations.

### Conversion to one-shot

Preserve the source of a conversion from a repeatable place.
[`ToOnce`](CORE_DECISIONS.md) retains all dependencies. A converted
borrow also keeps the owner live through invocation or discard. It
cannot outlive the owner or race a conflicting invocation. Use the
existing entry and environment with no-op cleanup for that borrow.
A captureless value needs no owner loan.

A repeatable temporary needs an owner through the last use of the
conversion. Materialize it in the enclosing scope where that lifetime
suffices. Reject an escaping borrow of that temporary. To transfer a
repeatable owner into an escaping one-shot value, use the ordinary
owned capture rule.

```text
fn run_once(work: own fn() -> Int64) -> fn once() -> Int64 {
  fn() own work { work() }
}
```

The wrapper owns `work`. Invocation drops it after the call. Discard
drops it without calling it. A bare `ToOnce` must never erase the only
cleanup action. Audit [operand uses](mir/mir.strat) and
[conversion lowering](backend/lowering/assignments.strat) together.
Keep mutable slots and nested signature components invariant in
multiplicity.

## Placement and lifetime

Compute placement in the existing MIR ownership pipeline, before
[referent elaboration](mir/elaboration/referents.strat). Use one
decision per runtime construction site. The lambda body, construction,
cleanup and cost verification must agree on that decision.

| Runtime captures | Proven lifetime | Storage |
|---|---|---|
| Empty | Any | None |
| Borrowed or mixed | One live instance in its activation | Stack |
| Borrowed or mixed | Outlives the activation or overlaps reuse of its slot | Reject |
| All owned | One live instance in its activation | Stack |
| All owned | May outlive the activation or overlap reuse | Heap |

1. Start with the existing frame dependency for each nonempty lambda.
   Preserve carried loans and invocation effects separately. Propagate
   the origin through moves, projections, aggregates, calls, conversions,
   nested environments and task handoff. A drop counts as a use.
2. Use the [ownership flow](ownership/root.strat) to collect escaping
   origins at returns, stores into longer-lived places and calls that
   can retain a value. Follow declared result sources and permitted
   stores. Include unknown retention conservatively. A read parameter
   alone gives no proof that a result cannot carry a dependency.
3. At each construction check whether a previous instance can still
   reach the same slot, including through a pending task, a container
   or a pending drop. Keep the existing fixed point over control flow.
   Propagate retention through nested owners until no decision changes.
   A local list alone need not force allocation. A list retaining the
   previous iteration's closure does.
4. Discharge only the creating frame's storage obligation for a heap
   environment. Check every remaining dependency against the actual
   destination. Boxing an outer closure must never discharge a borrowed
   inner closure's frame obligation. Reject unknown loan validity.
5. Lower the decision once in MIR. Represent absent storage, a stack
   slot and a heap allocation as alternatives. Derive deallocation from
   that choice and invocation multiplicity. Avoid independent flags on
   construction and entry. Keep storage for concurrent activations
   distinct.

A single escaping path can select heap storage for the whole site.
Charge each execution of that site, including executions on paths that
later discard the value. Keep stack placement for immediate calls,
scoped callbacks and loop iterations whose prior owner is dead.
No backend optimization may be necessary to meet a declared cost.

## Representation and destruction

Keep the existing three words for one-shot functions. For repeatable
owners, use the same entry, environment and cleanup layout as the
baseline. Measure the wider repeatable ABI before committing to it.
A captureless function has a null environment and no-op cleanup.
A fully borrowed environment needs no cleanup. A mixed
environment drops only its owned fields.

| Event | Responsibility |
|---|---|
| Move | Transfer the cleanup obligation and vacate the source |
| Repeatable call | Access fields in place and leave cleanup with the owner |
| Drop of a repeatable owner or uncalled one-shot owner | Drop initialized owned fields, then free heap storage if present |
| One-shot entry | Transfer fields to invocation locals and take responsibility for the allocation |
| One-shot exit | Drop remaining locals and release the allocation exactly once |
| Exit during argument evaluation | Drop the pending one-shot callee before entry |
| Borrowed conversion | Keep the source alive and leave destruction with its owner |

Use the same specialized field layout for construction, entry, drop,
alignment and allocation size. Erase proof captures. Follow the
allocator's existing zero-size convention. Heap cleanup must release a
block even when every field is plain. Keep owned stack storage writable
and live until final cleanup. Never run both structural cleanup and
local drops on the same field.

Change [MIR capture locals](mir/builder.strat) and
[backend entry](backend/lowering/bodies.strat) together. Repeatable
fields must refer directly to environment storage. Copying an assignable
field to an invocation local loses updates. Keep owned repeatable fields
out of the invocation's drop scope. Reuse [structural destruction](backend/structural/actions.strat)
and ordinary cleanup edges for early return, failed handoff, cancellation
and `?`. Preserve existing process-abort behavior.

Audit [layout](backend/shapes/laid_out.strat), parameter and result
passing, function views, indirect calls, specialization, symbol
reachability, optimizations and foreign boundaries. Keep unsupported
foreign callbacks rejected. The baseline needs no refcount, stack
header, pointer tag or runtime storage test on invocation.

## Cost verification

Pass the placement result forward with the verified body's inputs.
The [prover](prover/lowering/costs.strat) verifies source expressions.
It cannot discover an allocation by inspecting a later backend
instruction. Use existing definition and expression identities to
associate the charge with creation, including nested and generic
lambdas. Establish this pipeline dependency before accepting heap
placement. Keep Core unchanged.

Charge zero allocations for absent and stack storage. Charge one
allocation for each allocated block and its actual requested byte
count, including padding. Use existing symbolic layout terms for
generic payloads. Keep capture evaluation, invocation and destruction
costs distinct. Account for cleanup on discard and every exit. Moving a
closure and borrowing it for conversion allocate nothing.

Prove a zero-allocation bound for an immediate owned callback, a
callback passed to a scoped consumer, a returned named function and
a loop with no overlapping instances. Reject that bound at creation
of a returned capturing closure. Check exact byte bounds with aligned
fields and a generic instantiation. Check conditional creation and
loop counts. Calling a previously constructed closure incurs no second
environment allocation.

## Persistent storage and tasks

Keep [function carriers](type_properties/root.strat) through generic
substitution. Preserve today's `Storable` rejection for erased functions
until the following obligations have a sound representation. Ordinary
returns, records and collections do not require a blanket change to
`Storable`.

A function entering persistent storage must own its environment, contain
no loans to transient storage and satisfy the storage requirements of
every runtime field recursively. A captureless function qualifies.
A heap closure owning a record with a view into a local fails.
A closure owning another closure inherits its dependencies.

Prove the requirement where a value enters a `Storable` abstraction,
including generic arguments, constructors, field replacement, mutable
callbacks, returned values and writes through aliases. Preserve the
guarantee through opaque calls and separate compilation. A generic
body can rely on its declared bound without seeing its callers.

Start with a conservative rule for concrete calls. Use the existing
carrier flow to require evidence for every function component of a
value supplied under a storage bound. At construction establish that
evidence from the owned fields and their bounds. Require it on every
incoming path at a join. Transfer it on moves and preserve it through
a generic parameter with the bound. Treat an opaque function input
without such a guarantee as unknown. A missing dependency in a flow
summary cannot establish ownership. A successful persistent transfer
also forces any nonempty environment to outlive the sender's frame.

Use these two witnesses to decide whether existing contracts suffice.

```text
fn publish[T: Storable](queue: Channel[T], message: own T) { ... }
fn relay(queue: Channel[fn once()], work: own fn once()) { ... }
```

The call site of `publish` must distinguish an owned job from a borrowed job
with the same signature. The body of `relay` must establish the same
guarantee for its erased input or reject the send. Also check a generic
writer that installs a borrowed job in an existing slot. Checking only
the allocation site or only the initial constructor is insufficient.

Require exclusive ownership transfer for a one-shot job sent through
[Channel](../standard/tasks.strat). Test receipt, closed channels,
queued discard and cancellation. A scoped callback passed to
`Cell.update` need only survive the call. The value installed in the
cell must survive independently. Keep mutable repeatable functions
out of unrestricted shared storage until invocation through aliases of
`Shared.value` is proven safe. Test two independently obtained views of
the same shared value. Audit cycles through cells and channels before
promising deterministic release of queued callbacks.

If the existing signature cannot express the required guarantee,
keep that transfer rejected. Submit the witnesses, ownership traces
and smallest necessary correction for lead approval under the
[Core decisions](CORE_DECISIONS.md). Do not encode a missing type
distinction in an auxiliary table. Task transfer is a separate release
gate. The earlier slices make no promise that an arbitrary function
satisfies `Storable`.

## Delivery and regression coverage

Land one vertical slice at a time. Each slice includes its ownership
checks, lowering, proofs, migration, guide changes and focused tests.
Keep the released compiler as bootstrap. Review correctness,
simplification and regression coverage independently.

### 1. Establish lifetime and cost inputs

Preserve current acceptance while collecting placement constraints.
Exercise nested environments, callback results, external stores, loop
reuse and task joins. Fix the [generic ownership regressions](../integration-tests/ownership/generics/)
for callback stores through generic mutable arguments, converting
callees and parallel invocation. Move each reproducer into the active
suite with its fix. Confirm that the prover can consume placement
without a query back to an earlier pass.

### 2. Return and retain owned one-shot closures

Implement placement, destruction and cost verification for one-shot
values. Keep the repeatable ABI unchanged. Replace exactly two
rejections under the decision that independent owned environments can
outlive their creating slot.

- [Returning an owned environment](../integration-tests/codegen/escaping/return_environment.strat)
  becomes a run test that receives the captured string after return.
- [Retaining an iteration](../integration-tests/codegen/escaping/retained_iteration.strat)
  becomes a run test invoking two jobs in reverse order and checking
  distinct values.

Keep corresponding rejections for borrowed and mixed environments.
Preserve the rejection of a [view into consumed storage](../integration-tests/ownership/once/ownership.view_escapes-borrow_of_owned_capture.strat).
Extend the [resource fixture](../integration-tests/codegen/foreign/resource_released_once/root.strat)
with separate checks for uncalled discard, invocation, partial move,
early exit, replacement, collection destruction and nested cleanup.
Assert exactly one release per resource and verify its timing.

### 3. Borrow persistent fields on repeatable invocation

Complete the compatibility audit and benchmark the baseline. Switch
function properties, conversions, MIR entry, ABI and structural cleanup
together. Test the adder, a router with distinct handlers, a moved
counter, two counters from one site, a stack owner discarded without
a call and a heap owner called twice before drop. Reject a move from
a repeatable field, duplication through a record and simultaneous
mutable calls. Test private mutation across nested callbacks and a
proof that would be unsound if each call restored the initializer.

Preserve [conversion discard](../integration-tests/codegen/once/discard_conversion.strat)
and [repeated invocation](../integration-tests/codegen/once/repeatable.strat).
Repeat both claims with droppable stack and heap owners. Reject an
escaping converted borrow. Exercise the owned wrapper on invocation
and discard. Keep existing one-shot second-call failures.

### 4. Admit proven persistent transfers

Resolve the two storage witnesses before enabling channel messages.
Check both direct and generic sends, an aggregate containing a job,
a carried view hidden in an owned field, a borrowed conversion and
replacement through a mutable alias. Require negative cases to fail
before code generation. Run successful jobs after the creating
activation has returned.

### Validation across slices

- Add unit tests for ownership dependencies, placement, MIR drop paths,
  ABI layout and allocation terms. Use integration tests for program
  behavior and exact diagnostic codes.
- For changes to stored results or invalidation, exercise edits from
  local use to escape, owned to borrowed capture, and immutable to
  mutable invocation. Include an unchanged caller of an edited callee.
  Compare incremental and clean reports in both directions.
- Measure the current compiler and candidate on identical workloads.
  Include captureless dispatch, a hot borrowed callback, creation and
  discard, a loop retaining jobs, router lookup and a mutable counter.
  Record allocations, requested bytes, frame size, generated code size
  and time per operation. Inspect register passing and spills on each
  supported target. Keep benchmarks in `tools/`.
- A regression in the common borrowed path warrants evaluating a
  narrower representation before the ABI switch. Compare the same
  semantics and workloads. Keep one representation in the compiler.
  Require measurements and a separate language decision before adding
  shared ownership.
