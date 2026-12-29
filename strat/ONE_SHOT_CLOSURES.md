# One-shot closures

This proposal adds affine function values to Strat. A caller can invoke
a one-shot function at most once. The caller can also discard it. Either
operation consumes the value. Moving the value transfers that choice.

The motivating call in [the advisor](../tools/strat-advisor/jev.strat)
can transfer the response directly into a slot.

```text
val outcome = send(ref client, ...)
results_cell.update(fun(slots) move outcome {
  if index < slots.length() {
    slots[index] = Some(move outcome)
  }
})
```

Creating the closure moves `outcome`. A successful assignment transfers
the response to the slot. An out-of-range index leaves the lambda
responsible for dropping the response. If the recipient discards the
callback, the recipient drops the response through the closure.

Closure creation allocates no heap storage. The creating activation
provides environment storage. This proposal retains Strat's existing
escape restrictions and adds no heap promotion or reference counting.

## Language decisions

### Invocation and ownership

```text
fun apply[Item, Output, capability Granted](
  item: move Item,
  transform: move (fun once(move Item) -> Output can Granted),
) -> Output can Granted {
  transform(move item)
}
```

`once` is contextual immediately after `fun` in a function type.
Existing identifiers such as [once](../standard/regex.strat) remain valid.
Declarations and lambdas without owned captures produce repeatable values.

| Property | `fun` | `fun once` |
|---|---|---|
| Invocation | Reads the function | Consumes the function |
| `Plain` | Yes | No |
| `Copyable` | Yes | No |
| Satisfies a repeatable requirement | Yes | No |
| Satisfies a one-shot requirement | Yes | Yes |

The table assumes compatible signatures. Preserve parameter modes, proof
positions, result types, capabilities, contracts, costs, `views` and
`modifies` checks. Permit the conversion at a function value boundary.
Keep type arguments, mutable storage and nested signature components
invariant in multiplicity. A write through an alias must never install
a one-shot value in a repeatable slot.

A call expression supplies the consuming use of its callee. Write
`transform(move item)`. Passing an existing one-shot binding on to another
owner uses the ordinary spelling `move transform`. A temporary already
provides ownership. A borrowed function can be inspected or forwarded
by reference. Invocation requires an owned value. Do not add a special
parameter-mode rule.

Evaluate the callee once before the arguments. Move a one-shot callee
into an owned temporary at that point. A later argument cannot invoke
the same binding. An early exit from an argument drops the temporary.
The call transfers ownership to the lambda at entry. An ordinary move
out of a projection must satisfy the existing move-path rules.

Converting a repeatable value copies its two words and preserves every
dependency. The source remains repeatable. The resulting value obeys
the one-shot rules even when the compiler knows its code address.
Two separate conversions of a repeatable binding are legal. Borrow
compatibility still governs their effects.

### Capture clauses

Use the canonical order `fun(parameters) move x, y modifies counter { ... }`.
Each clause is optional. Resolve each name in the enclosing lexical
scope. Reject unknown names, duplicate binding IDs across either clause,
and a parameter that shadows an explicit capture. Require an available
owned binding for each `move` entry. Reject capture through a shared or
exclusive loan and movement across the proof/runtime boundary.

An explicit entry takes the entire binding at creation, even when the
body never reads it. Apply the same demand as an `move` argument.
[Move classification](mir/moves.strat) copies a plain value and moves
a non-plain value. Preserve the binding's assignability. Mutation of
private owned storage needs no outer
`modifies` permission. A captured callback can still modify external
storage and must satisfy the existing effect rules.

A lambda with any owned capture has multiplicity `Once`. All other
captures retain the existing inference and field-sensitive borrow rules.
An inner lambda can borrow an outer owned capture while it lives.
Moving that capture into the inner lambda consumes it in the outer body.
A repeatable outer lambda cannot move a borrowed capture on behalf of
an inner lambda. Each intervening lambda must have sufficient authority.

### Results and effects

Treat an owned capture as an owned parameter at lambda entry. Check the
body for every instantiation. Apply the same rules to returns, stores
through mutable arguments, modified captures and nested closures.

| Source of a result | Rule |
|---|---|
| Owned list moved into the result | Transfer the list and its dependencies |
| Slice into that list's owned buffer | Reject the dangling view |
| View field moved out of an owned record | Preserve the loan on the original referent |
| Independent borrowed outer binding | Preserve its existing lifetime and access restrictions |
| Inner closure borrowing an owned capture | Reject escape past destruction of the capture |

Keep the distinction between borrowing storage and transferring its
contents in [MIR result sources](mir/builder.strat). An indirect call
can still have an environment source. An explicit `views` clause still
limits the result. Check the concrete lambda before erasing its capture
types. Never infer that a consumed environment can lend its own storage
after return.

## Core approval request

The [Core design](CORE.md) and [decisions](CORE_DECISIONS.md) are frozen.
Obtain lead approval before editing Core, its invariants or its syntax
document. Submit the following witnesses and consumer obligations.

```text
fun invoke(work: move (fun once())) { work() }
fun discard(work: move (fun once())) {}
```

Both declarations accept the same function value. Neither body can
assume that the value is copyable. A second invocation in `invoke` must
fail even when a caller supplies a named function. The advisor example
also consumes an enclosing binding before any invocation.

| Proposed change | Obligation |
|---|---|
| `FunctionType.multiplicity` with `Many` and `Once` | An indirect caller must determine consumption without seeing the closure body. Type properties and layout depend on the same choice. |
| `CaptureAccess.Owned` | Creation moves a binding. All four current access variants retain access to the outer binding. |
| A function conversion from `Many` to `Once` | The destination needs a cleanup pointer. [MIR lowering](mir/builder.strat) can currently look through `Widen` to reuse a place. This conversion must materialize a new value. |

Propose a distinct `Conversion.ToOnce` for the last obligation. If the
lead approves expressing it with `Widen`, distinguish it by the source
and destination types at every place-preserving conversion site and
omit the new variant. Implement one representation. Record the approved
decisions in [Core syntax](CORE_SYNTAX.md) and the design documents.

Keep the existing capture ID and use the lambda's lexical scope to
distinguish the captured value from a later reinitialization of the
outer binding. Use the existing indirect callee expression and move
form. Add no call flag, second signature, capture side table or parallel
tree. If a consumer cannot express an obligation, return to the lead
with the smallest failing program before extending the form.

## Ownership and destruction

### One owner for each environment payload

The creating activation supplies bytes. The live one-shot value owns
the initialized capture fields in those bytes. Ownership analysis
plans destruction of the value at ordinary drop points. Environment
storage has no independent structural drop.

| Event | Ownership after the event |
|---|---|
| Create | The closure owns the moved fields. Moved sources are vacant. |
| Forward or store | The destination owns the closure. The source is vacant. |
| Discard or overwrite | The closure's cleanup routine drops its owned fields. |
| Invoke | The callee owns the fields. The caller's closure is vacant. |
| Move one field to the result | The result owns that field. The callee drops remaining initialized fields on exit. |

For example, pass a closure owning two resources through a generic
identity function and then into `Option.map`. On `None`, the parameter
drop releases both resources before the call returns. On `Some`, a
lambda returning the first resource releases only the second. Dropping
the result releases the first. The creating activation never releases
either resource separately.

Use [move analysis](mir/moves.strat) for the two new consuming uses.
Collect an owned operand for each owned capture at construction.
Collect the owned callee operand at indirect invocation. Preserve the
distinction between an explicit move and an implicit copy of a plain
value. Check the move and activate the callback's effects from the same
incoming value before clearing its dependencies. Use ordinary move
paths for branch joins, loops, partial moves and reinitialization.

In [ownership](ownership/root.strat), transfer each moved value's
dependencies into the closure. Keep the lifetime of the environment
storage separate from the source binding. Reinitializing or mutating
the vacated outer slot must have no effect on the moved value. Preserve
transitive shared loans, exclusive loans and forwarded callback effects.

In [MIR](mir/mir.strat), distinguish ownership from the physical
`Value` or `Address` capture form. A copied read capture can already use
`Value`. Give an owned capture `Claim.Owner` and initialize its move
path at lambda entry. Bind it directly to the environment field where
possible. Feed it through the same [drop planner](mir/drops.strat) as
other owned locals. [Elaboration](mir/elaboration.strat) writes the
planned drops and conditional flags. No runtime `was_called` bit is needed.

### Representation and cleanup

An opaque recipient such as `discard` knows the function signature and
cannot derive the capture types. The current pair of entry point and
environment address gives it no operation for releasing an arbitrary
payload. Waiting for the creating frame to exit can retain a resource
past an overwrite or reuse its storage before destruction.

Use the following representation for the first implementation.

| Type | Words in order |
|---|---|
| Repeatable | Entry point, environment address |
| One-shot | Entry point, environment address, cleanup entry point |

The extra word buys immediate destruction through an erased signature.
It increases the size of one-shot values and can affect register passing.
Keep the repeatable ABI and the existing invocation prefix. A converted
repeatable value gets a shared no-op cleanup routine. It needs no
adapter environment. A one-shot closure with no droppable captures uses
the same routine.

For each specialized environment needing cleanup, emit a routine taking
the environment address. Derive field offsets from the same ordered
capture layout used by creation and entry. Emit ordinary structural
drops for owned runtime fields in the compiler's normal destruction
order. Skip borrowed and erased fields. A nested one-shot value uses
its own cleanup pointer. The routine never frees stack storage.

- Extend [shape layout](backend/shapes/laid_out.strat) and
  [function word access](backend/lowering/places.strat) together. Audit
  parameter passing, returns, aggregates, specialization keys, symbol
  reachability and indirect-call optimization for two-word assumptions.
- Use [structural drop](backend/structural/actions.strat) to dispatch
  the cleanup pointer when MIR drops a one-shot function. Include the
  indirect cleanup call in code reachability and effect analysis.
  Preserve ordinary drop cost accounting. Reject structural copies.
- Keep [closure construction and entry](backend/lowering/bodies.strat)
  on the same field layout. The call consumes the value and transfers
  the fields directly to the body. There is no cleanup call after entry.
- Keep one-shot callbacks out of foreign callback signatures until an
  explicit foreign contract can enforce consumption and cleanup.

### Storage lifetime and tasks

[Environment placement](mir/elaboration/referents.strat) currently
creates a temporary at `Close` and can mark its storage constant.
Owned fields can become vacant or be reassigned. Keep their storage
writable. Preserve the referent through moves, aggregate storage,
forwarding calls, returns to the creating frame and the final drop.
A drop is a use of the environment even if the body is never called.

A frame dependency alone cannot prevent two live instances of the
same lambda from sharing a slot across loop iterations. Model each
construction as initialization of its environment storage. Reject
reuse while a prior value can still reach the slot, including through
a container or pending task. Check this before executable MIR assigns
physical storage. Use the existing construction site and lifetime
machinery. Require a regression that retains the first instance across
a back edge. Permit reuse after invocation or destruction.

Apply the existing [task compatibility rules](OWNERSHIP.md) to the
consuming access and all dependencies. A sibling cannot invoke or
discard the same value. A task-local closure needs task-local storage.
Keep the parent storage live until join. Account for cancellation
before entry, early returns, `?`, failed task handoff and normal exits
using the existing cleanup edges. Verify which edges actually run
destructors. Preserve the runtime's existing behavior on process abort.
Do not introduce unwinding as part of this feature.

## Proof obligations

[Mutable capture analysis](prover/mutable_captures.strat) follows
callbacks through captures. Keep this traversal for owned captures.
Separate a write to private storage from a write reachable through
that storage. For example, invoking `run` below invalidates facts
about `count`.

```text
var count = 0
val increment = fun() modifies count { count += 1 }
val run = fun() move increment { increment() }
run()
```

Prove a regression in which a moved outer binding is reinitialized
before the call. Facts about the new value must never establish facts
about the captured value. Snapshot owned inputs at creation using the
existing value semantics. Treat a captured callback's effects at
invocation with the same precision as a forwarded callback's effects.

Check callback preconditions at invocation. Expose postconditions only
on paths where the callback returned. Keep `callback.ensures(...)` and
symbolic cost references available after consumption. They describe the
entry value and do not execute it. Reject direct invocation of an affine
callback in a specification or proof that would consume runtime state.
Preserve the distinction between zero calls and one call in cost proofs.
Do not assume that cancellation or an empty option invokes the callback.

## Implementation sequence

One contributor owns a vertical slice through all consumers. Independent
reviewers check correctness, simplification and regression coverage.
Finish each slice with a working bootstrap. Do not admit a program before
ownership, verification and code generation agree on its semantics.

### 1. Function values and consuming calls

Obtain approval for multiplicity and conversion. Parse and print the
type, preserve it through syntax walks, resolution, type substitution,
inference, specialization, diagnostics and persistence. Default named
functions and existing intrinsic signatures to `Many`. Check
[function compatibility](type_checker/requirements.strat) and
[structural properties](type_properties/root.strat) together. Audit
type equality, implicit reads, runtime shape equality and generic
bounds. A one-shot function keeps the existing restrictions on stored
views and callback carriers.

Implement conversion, the three-word layout, no-op cleanup, callee
evaluation and consumption in this slice. Keep owned capture syntax
unavailable. Run a repeatable function through a one-shot parameter
and return a converted function to a caller. Verify the same function
can still be passed to a repeatable API. Reject duplication, reverse
conversion and repeated invocation.

### 2. Owned captures and destruction

Obtain approval for owned capture access. Extend the existing explicit
capture list with the clause kind. Preserve source spans, lexical
resolution, shadowing and renaming. Check captures against enclosing
bindings during type checking. Let ownership decide availability and
conflicting loans. Include explicit captures in traversal and
dependency collection even if the body never uses them.

Implement ownership transfer, invocation, cleanup, environment lifetime,
borrowed results, nested effects and prover obligations together.
Start with the two-resource example. Verify both dispatch paths and
storage reuse before exposing the feature. Exercise task compatibility
and cancellation here, before migrating any task API.

### 3. Library contracts and bootstrap

Build a stage-one compiler with the installed release and its library.
Use the stage-one compiler with the checkout's library for new syntax.
Keep compiler sources parseable by the bootstrap release. Compiler
tests can supply new syntax as source literals. Delay use in tools
built directly by the release until the toolchain supports it.

Migrate [Option](../standard/option.strat) and
[Result](../standard/result.strat) first. Audit `unwrap_or_else`,
`map`, `map_error`, `and_then` and other conditional callbacks at
their definitions. Change a parameter to `move (fun once(...))` only
when all paths consume it at most once. Preserve callback contracts,
capability inference, result dependencies and cost bounds. Verify
existing callers, including wrappers and callers that take a function
as a value. Changing a parameter mode can break higher-order signatures.
Keep callbacks used for iteration repeatable.

### 4. Task and resource APIs

Start with [Cell.update and Cell.read](../standard/tasks.strat).
The [shared update intrinsic](core/intrinsics.strat) already transfers
an owned input to its repeatable callback. Use that input for the
one-shot value. The wrapper receives a fresh owned parameter each time.

```text
intrinsic.shared_update(self.state, input: move change, change: fun(value, callback) {
  callback(ref value)
})
```

Keep the intrinsic's existing signature and lock protocol. Verify the
owned input preserves the callback's capture dependencies. Keep the
current restrictions on effects under the lock and on storable outputs.

Migrate `Limiter.hold` before `Pool.using`. Transfer `open` and `work`
into the closure passed to `hold`. Check cancellation, resource reuse
and opening failure separately. Audit [temporary file and directory
helpers](../standard/files.strat) for early failures. Migrate
`with_timeout` after a task test verifies the losing branch's cleanup.
Update the advisor example and [the language guide](../GUIDE.md).
Document conversion, invocation, borrow limits and destruction timing.

## Regression and release gates

Each test states one claim. Split the cases in each row into focused
tests. Keep existing language claims unless an approved decision above
explicitly replaces one. Record the decision and the exact old and new
claims with any changed test.

| Owner | Cases |
|---|---|
| Parser and resolution | Contextual `once`, canonical clause order, duplicate names, unknown names, shadowing, formatting round trip |
| Type checker | Conversion in each direction, incompatible effects, nested mutable slot, `Plain` and `Copyable` bounds, explicit copy, aggregate copy, foreign signature |
| MIR and ownership | Borrowed invocation, same callee used by an argument, use after capture, plain capture, second call, mutually exclusive calls, possible prior call, loop reinitialization, projection moves |
| Lifetimes | Returned slice into owned storage, returned carried view, result stored through a mutable parameter, escaping nested closure, retained loop instance, forwarded environment |
| Prover | Transitive mutation, reinitialized outer binding, precondition failure, conditional postcondition, zero invocations, cost bounds |
| Backend | Repeatable and one-shot layouts, conversion through a return, mixed owned and borrowed field offsets, cleanup reachability after optimization |
| Tasks | Sibling consumption, incompatible accesses through a moved callback, cancellation before invocation, join after invocation |
| Incremental | Edit only multiplicity, then only capture access. Verify signature consumers, ownership, proof and generated code refresh. |

Use an observable resource with a release counter in a focused
pipeline runtime fixture. Check the counter before leaving the creating
frame and again after return. Give two resources distinct identities.
Test discard through an opaque parameter, overwrite, forwarding, nested
cleanup, partial consumption, argument failure and early return. A
successful process exit cannot establish that a resource was released.
Keep representation checks in package tests. Put whole-program
acceptance, diagnostic and execution claims under `integration-tests/`.

Persist multiplicity and capture access through the existing database
format and dependency traversal. Follow the repository's versioning
rules for incompatible rows. Run incremental scenarios forward, backward
and forward again against clean reports. Check recomputation in the
owning package's database tests.

Run only the affected package tests locally. Use the installed release
where it supports the change. Follow [the bootstrap instructions](../README.md)
when the checkout compiler is required. Run the affected standard
library test files with `--skip-proofs`, the changed tool's tests and
only the new integration paths through the runner. Run the incremental
suite with `STRAT_COMPILER` pointing at the checkout build. Run the
document tests when adding executable guide examples. Push each finished
slice promptly. CI owns the full bootstrap, proofs and integration suite.
