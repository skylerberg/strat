# Completing the Core design

Codex made the decisions below after the
[joint checkpoint](https://github.com/skylerberg/strat/tree/a70cbb90ce4bbcd43e982f92579bae19aafae890/strat).
The [abstract syntax](CORE_SYNTAX.md) includes them. The
[original decisions](CORE.md) remain the basis for the design.

## Boundary of a successful definition

Resolve names and check all declarations needed by a recursive group
before checking its bodies. Build each definition from its own binders,
checked clauses and body. During checking, borrow the relevant declaration
fields directly. Keep unresolved references and solver variables local
to the check. Publish only complete definitions. Derive callable types
from declarations on demand in memory. A separate stored signature would
give every edit two representations to update.

A check returns its outcome and its diagnostics. Callers combine
diagnostic lists in source order. They branch on the outcome. Only the
diagnostic renderer inspects the lists. A failed definition invalidates
its previous success. Retain the lookup dependencies needed to revisit
it after an edit. Block dependent publication while continuing independent
checks. A failed batch must never pair a new body with stale facts.

Core records the types, choices and obligations needed to check the
program. Ownership determines loan conflicts and transfers. The prover
determines validity. Neither result is an input to inference. Passes
consume complete definitions with proven coverage for their reads.
A pass cannot fetch a missing definition. The [query budget](DEPENDENCY_LOADING.md#query-budget)
is a constraint on batch preparation.

## Identity, evaluation and scopes

| Identity | Scope | Use |
|---|---|---|
| Definition ID | Stable across edits of the same declaration | Lookup, dependency edges and storage |
| Local ID | One definition including nested lambdas | References, captures and contracts |
| Member ID | A reflected binder in that definition | Field or variant selection |
| Generic parameter | Owning definition and typed slot | Substitution and bounds |
| Node | One version of a body | Evaluation sites, projections and MIR program points |
| Origin | Written construct in the owning file | Diagnostics and provenance |

[Program points](prover/lowering/verify.strat) distinguish statements,
branch sites and block results. Give expressions, statements and evaluated
index or range projections fresh node numbers. A point also identifies
its phase, such as before a block result or after a statement. A copied
origin can describe several points. Keep the definition and instance
outside each node number. Never join points from different bodies by
number alone.

Specialization preserves IDs for surviving occurrences. When unrolling,
allocate fresh IDs for every new occurrence and locally introduced
binding, including nested patterns and lambdas. Rename their references
in the same traversal. Retain the IDs of free locals and the original
diagnostic origins. Allocate deterministically in expansion order from
the end of the original allocation range. A proof and a MIR fact may
share a point only when both refer to the same expansion. Keep generic
checks on the generic body. A specialized proof consumes facts for its
own expansion when required. Test two iterations containing a local,
a capture and an indexed write. Distinct occurrences must have distinct
points while both writes to a captured outer binding reach the same ID.

The pattern in `let` enters scope only on success. The initializer and
failure block use the incoming scope. A guard sees successful bindings.
An owning pattern may need a temporary view until the guard succeeds.
[MIR](mir/builder.strat) allocates that view locally. A failed guard must
leave the scrutinee available to later arms. Keep the individual origins
of alternatives, even when the body sees one set of IDs.

## Function boundaries

A header carries identity, source, visibility and test membership.
The declaration kind owns every parent reference. A capability method is a
function whose kind names the capability that it implements. Validate its
signature once against that capability. A type satisfies a capability set
when it implements every member, so no declaration relates a type to a set.
A provider records the selected method for each capability. A member test
names its test group. The group's block runs the test with the capabilities
that enclose the statement. Keep default providers in the built-in provider
catalog. Capture only their selected identities in the capability.

Expand every capability set during resolution. Requirements, callees, costs
and bindings then name atomic capabilities only. Keep the declaration of a
set for other modules and for invalidation.

Give a sink its own variant of `CapabilityBody`. A `Callable` with a result,
effects or a postcondition could then never be a sink, and a consumer needs no
check of a flag. A call of a sink uses the existing capability callee and
requires no capability, because no requirement in Core names a sink. A
provider of a sink uses the existing `Provide` form with the mode `own`. The
kind of a capability set separates sets of sinks from the sets that a `can`
clause names.

MIR separates `SinkStart` and `SinkEnd` from `ProvideStart` and `ProvideEnd`.
A sink is not part of the scope that a call packs, so passes over that scope
ignore sinks. `SinkStart` holds a loan, because an owned provider may hold
views of the locals of `main`. Codegen gives each provided sink one static
slot, which holds the provider's record while its `provide` block runs.

Core has no form for `echo`. `standard.debug.echo` is a sink whose built-in
provider is the runtime operation `report_echo`. Codegen lowers the operation at
the site of the call, so the output shows that site without a rule of the
language.

Check the providers of `main` for cycles over the whole program. The check
treats a provider as one node, because two methods of one provider share its
state and its lock. An edge follows each sink that a provider's methods reach,
each capability that they capture from `main`, and each callback that they may
receive.

Pack the providers of a call when lowering it to MIR. A function with runtime
capabilities receives one hidden pointer to a struct with one slot for each
capability. Markers and `panic` need no slot. The operations of `tasks.Run`
and of `streams.Handles` are internal to the standard library and always share
a provider, so each of the two sets takes one slot.

A function's full contract owns expressions with local references.
A callback contract uses its own parameter bindings and can refer to
enclosing bindings. Give each anonymous callback input an ID too, so
substitution by position works without invented names. Maintain the
distinction between an erased proof parameter and a runtime value whose
type happens to have zero size.

For a transparent proof, expand the defining equation from the checked
block and result at the point the prover needs it. Include the body
in the contract dependency of clients that unfold it. Preserve the
existing [variant facts](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/elaborator.strat) inferred from
postconditions. Extract them once from checked clauses for consumers
that use them to narrow a result or a parameter. Key this derived index
by the contract revision. It does not own a second copy of the clauses.

Keep full symbolic costs on declarations and loop clauses. A function
value carries only the cost guarantees expressible at its type. Normalize
the cost resource, bound and amortization when projecting those guarantees.
A change in a callback bound can invalidate a higher-order caller even
when the parameter and return types stay equal. Inferred function aliases
preserve conditional capabilities.

A provider expression evaluates each supplied value once in source order.
Its mode distinguishes ownership of a temporary from access to existing
storage. Each provision identifies the implementation and its solved
arguments. Install the providers for the body and restore the outer
bindings on every exit. Dispatch uses the selected operation ID. Preserve
the receiver's access restrictions when forwarding through a helper.

## Calls, storage and control flow

The [runtime walk](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/core/core_walk.strat) must skip proof arguments even
if the callee is outside a selective load. Keep the set of their positions
on the call. Most calls have the empty set. Compute it from the checked
parameters once. Check the set against the target when building Core and
invalidate callers on parameter erasure changes. No argument repeats
its label, parameter type or input mode. An indirect call uses its
function expression's type. A direct method call supplies the receiver
first. A capability call gets its provider from the enclosing scope.

A cursor's advance retains the whole typed call expression. This refines
the checkpoint's bare `Call` payload so the prover can evaluate it without
manufacturing an expression ID or an `Option` type. The iteration
invariant proves the call and receiver shapes. A loop variable is in
scope only on the successful branch. Check the final failed advance too.
A break must allow a second loop to resume from the advanced cursor.

| Form | Decision preserved |
|---|---|
| `Read`, `Move`, `BorrowMut` | How this occurrence uses storage |
| `Copy` | An explicit copy with its cost and possible retained views |
| `ToOnce` | Convert a repeatable function to an affine value while retaining its dependencies. |
| `Widen` | A checked change to a sum, a larger variant union or the base of a refinement |
| `Refine` | Construction of a named refinement and the obligation of its invariants. The type checker decides variant membership from the control flow, so no conversion restricts the variants of a sum |
| `ToView` | A view of an existing place or a materialized value |
| `ToOwned` | Acquisition of the computed value into owned storage |
| `RequireCopy` | An owned position reads a place without `own`. The source must stay available, so the type must be plain |

Keep the last two separate until [MIR consumption](mir/builder.strat)
can express both directly. Apply the shared type property rules for
copying values that contain views. Use the bounds at the generic
definition when checking its body. A lowering pass must retain a
temporary owner for the lifetime of the view. Preserve branch-specific
conversions before joining values. A branch that returns or diverges
cannot supply a value or an implicit conversion to the join.

For `map[key()] += delta()`, evaluate the receiver and key once. Use
the selected read operation to obtain the old value, evaluate the
right operand, apply the scalar operation and write through the selected
mutable access. End the read loan before taking the exclusive loan.
A missing key must still fail the read. For `map[key()] = value()`,
evaluate the receiver, index and value once in that order and invoke
the setter. Neither form needs a search for another method.

For element iteration, bind a nontrivial iterable once in an enclosing
`let`. The collection, count and element refer to the same stable place.
The collection identifies the loan owner. It causes no additional
evaluation. The count is checked before iteration. An enumerated mutable
loop binds the position as a read-only ordinal in the body and matches the pattern against the slice. Its proof sequence
pairs each position with its slice even when the ordinal is discarded.
Otherwise the position exists only while selecting an element.

A mutable element place ending in a range selects a partition. The
frontend establishes that distinct positions select disjoint ranges of
the collection and cover it in order. A mutable accessor alone gives no
such guarantee.

A short-circuit connective checks its
right operand only on the appropriate edge. Bindings introduced by a
successful pattern test follow that edge. Preserve the evaluation order
of scrutinees, guards and arm bodies. A failed guard continues matching.

A read position gives its demand to the forms that select or build its
value: branches, blocks, literals and constructors. A call computes a
value of the plain parameter type. The elements of a list literal in a
read position are views when a view of the element type is stored inline.
A constructor of such a type builds the view itself from views of its
fields, and allocates nothing.

A contract records the variants that a Boolean result implies for a read
input. The checker derives them once from the `ensures` clause when it
prepares the signature. A caller narrows the argument of a condition the
same way for a pending callee and a stored one.

Keep one sequence literal with ordered elements and an applied result
type. MIR chooses storage for arrays, empty lists and nonempty lists.
Use the shared lowering decision for allocation cost and lowering
dependencies. An empty list literal can supply a static view. An element with a view must retain its own dependencies.


## Example of a checked body

Consider an indexed access followed by a field read. Let `boxes`
have type `List[Box[Int64]]` and let `Box[T]` have a single field
`value: T`. In `boxes[i].value`, the checker selects built-in element
access for the list. The relevant fields of the resulting tree are

```text
Read
  root       Local(boxes, List[Box[Int64]])
  projection Index(Read(Local(i)), Builtin)   -> Box[Int64]
  projection Field(None, 0)                   -> Int64
  result     Int64
```

The names above stand for local IDs. Each projection owns its own
origin. The field index depends on the shape of `Box`. Inserting a field
before `value` changes the index even if the result is still `Int64`.
The prover checks the index bound. MIR can copy the resulting integer.
Changing the access to `boxes[i].value = n` reuses the place as the
target of `Assign`. It introduces no read of the old field value.

## Reflection and verification

The generic body describes the traversal. Check its clauses with the
same inductive loop rules used for an ordinary counted loop. Use one
shared interpretation of a member domain in proof, size-change analysis
and generic MIR, replacing the [current reconstruction](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/core/root.strat)
of a statement from an expression. The domain is the visible variants,
the runtime fields of the selected record or variant, or the tuple
elements. An empty domain executes no body. The initializer contributes
its value expression as the step. A successful step extends the sequence
of processed members. An early return leaves the construction immediately.

When the subject is concrete, specialization can enumerate members. Carry
the clause checks at entry and at each continuing step in the proof
expansion. Reuse ordinary verification of the clauses and their original
locations. An unrolled block by itself cannot establish a written loop
invariant. Do not charge an assertion, predicate or initializer twice.
When a proof still has an abstract subject, retain the loop and its
type parameter. A missing concrete type in a required batch is a loading
failure. It cannot turn a concrete subject back into a generic one.

The selected reflection arm binds a type parameter for each shape
component. Keep the fallback arm distinct from the explicit `Other`
shape. Field and variant metadata depend on the concrete declaration,
including order, field names and proof erasure. Reflect tuple elements
by index. Lower `ArrayElements` to a full range view when the element
type is known. No source node serves as a member key.

Checked construction evaluates each field or base once. It can fail
without violating an obligation to construct a valid value. Hold the
candidate privately through the runtime check. Expose it only on success
and drop it on rejection. An early return from a later initializer must clean up earlier owned fields. Validate each layer of a
nested refinement separately. Record the same invariant dependency for a
base as for fields. Today [call edge collection](prover/call_edges.strat)
has a special case for checked fields. A shared traversal must cover both.

## Traversal and persistence

A structural walk visits every stored child once per occurrence. Reuse
that walk with the following reach rules. A semantic consumer follows
control flow separately. A walk reports possible dependencies, including
those on untaken branches.

| Reach | Additional children beyond the previous row |
|---|---|
| Runtime | Executable expressions, compiled assertions, runtime captures, function values, arguments, fields, providers and implicit operations |
| Executed including proofs | Proof blocks, theorem calls, proof arguments, proof fields and captures, choices, evaluated and proof assertions |
| Everything | Specifications, bounds, contracts, potential, invariants, loop clauses, type annotations and substitutions |

Each selected use reports the narrow target, substitution, effects and
origin. An index update contributes its read and write operations. A
cursor contributes its ordinary advance and any default measure in the
appropriate reach. A default measure has no runtime cost. A type
invariant has a runtime edge where checked construction invokes it.
Resolve implicit operations from loaded declarations with the same
functions used for lowering. Include selected type facts, shape and
membership dependencies even if no function is called.

Keep a compiled assertion's message available after loading. Capture
the text needed to render it during elaboration. The evaluator and
prover use the checked condition and assertion kind. Preserve evaluated
assertions as compile-time obligations. Retain source text only where
the language makes it observable. Store origin information for every
diagnostic that survives a reload.

Use the existing declaration key and versioned database. Change the
schema identity when changing the encoding. Publish whole definitions
with their dependency updates in the same transaction. Do not store
the old representation alongside the new one. Decode typed IDs and
validate their kind, header agreement, index bounds, local scope and
target coverage before a pass relies on them. Check cross-definition
properties against the required loaded targets. Load each selected definition in full.
Omit targets referenced solely by bodies the pass will not read.

Separate a declaration's public facts from its body for invalidation.
Reuse the existing [dependency model](DEPENDENCIES.md). Fingerprint
resolved facts in canonical order and preserve source order for
evaluation. Refresh resolution edges and diagnostic origins on every
recheck, even if the facts compare equal. Keep generated IDs deterministic.
A new body revision invalidates any location-sensitive facts keyed by
its nodes. An owner membership change invalidates completeness checks.
An edit to an implementation body leaves proofs of clients that use only
the operation contract reusable.

Keep [ghost state](https://github.com/skylerberg/strat/blob/9d75d76fa0ad8f9148fd25a8f9b2e0d2086bf5ae/strat/GHOST_STATE.md) in the prover. Generated ghost
actions identify their program points in the body under verification.
They never become runtime expressions or fields of a Core definition.

## Review before replacing the current representation

Establish each property on a clean check, a reload and a relevant edit.
Preserve existing diagnostic codes and positions for unchanged behavior.
Use focused package tests for internal facts, pipeline database tests
for edits and integration tests for observable language behavior.

| Case | Distinguishing observation |
|---|---|
| Two equally valued array lengths with different names | Editing the newly referenced constant invalidates the user. Editing the old one does not. |
| Explicit type argument inserted before the source type changes | The explicit call fails. The inferred call adapts. |
| Unchanged method body after an owner bound changes | The call rechecks against the new bound. |
| Two operations reorder, then a third is added | Existing calls retain their targets. A provider that lacks the added operation fails. |
| A transparent proof body changes | Clients unfolding its equation reprove. Clients of an opaque proof depend on its contract. |
| A callback gains an erased parameter | Proof traversal sees its argument. Runtime evaluation skips it. |
| Nested callback writes a sibling's capture | The prover loses stale facts. Forwarding alone leaves the callback binding intact. |
| A guarded match fails after inspecting an owned payload | The next arm can still consume the value. |
| List and array literals contain borrowed fields | Source lifetimes, evaluation order and allocation costs agree with the resulting storage. |
| A cursor breaks early and resumes | The second loop sees the suffix. Concurrent reads of the advanced cursor remain illegal. |
| A reflective loop has zero fields or an early exit | Entry obligations survive. Later initializers do not run. |
| A checked record or refinement gains a runtime invariant | The specialized caller starts returning `None` for rejected input. |
| A direct dependency has an unloaded body dependency | A signature-only consumer succeeds without reading the latter. Missing required input fails batch preparation. |

The migration includes all readers of each removed form, including
tools and stored hashes. Preserve the existing regression claims through
public behavior tests. Delete temporary construction paths before moving
to the next representation. Changes to intrinsic declarations, MIR
ownership analysis and the representation of mathematical collections
are independent of adopting this design.


### Type operations to verify during the rebuild

The [former type helper tests](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/diagnostics/type_display.tests.strat)
covered the following claims outside diagnostic formatting. Test each
claim in its owning pass as the corresponding operation lands.

- Traverse function results and find proof-only integers inside tuples.
- Substitute into tuples and callback effects. Keep owner and method
  bindings distinct and compose them. Type and capability slots with the
  same index are distinct. Publish one argument per binder in declaration
  order regardless of constraint order or refinement of a binding.
- Normalize a view of a mutable borrow. Erase views on function inputs
  and outputs where required by lowering.
- Check shared projections, carried-only restrictions, empty and omitted
  views. An exclusive result cannot narrow the promised place to a field.
- Slicing an array yields a list of its element type. Reject nonsequences.
- Canonicalize each capability once. An unconditional requirement subsumes
  a conditional requirement for the same capability.
