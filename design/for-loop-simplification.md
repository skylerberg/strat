# Simplifying for loops

This proposal targets one counted loop representation in MIR. Core would
retain the distinction between ranges and indexed elements because the
checker and prover need the element place, its access mode and its lender.
Reflective iteration and quantifiers keep their current semantics.

Three decisions determine whether we can remove cursor iteration. Decide
each separately. Keep the current implementation for any behavior whose
replacement has yet to meet its acceptance criteria. Remove `Pull` only
after its last consumer has a verified replacement.

## Proposed language rules

| Source | Proposed behavior |
|---|---|
| `for i in start..stop` or `start..=stop` | Evaluate both bounds once and preserve endpoint semantics. |
| `for x in items` or `for x in make_items()` | Evaluate an indexed collection once. Borrow each element for reading or copy a `Plain` value. Keep the collection alive through loop exit. |
| `for x in mut items` | Borrow each mutable element exclusively. Preserve the length and the loan on the collection. |
| `for x in own items` | Retain explicit consumption where a counted implementation can move each element once and dispose of the remainder safely. Preserve existing owned array behavior. |
| `for x in cursor` | Use an explicit advance in a sequential `while` loop if the proof migration succeeds. |
| `concurrent for` | Apply the same counted domain rules, subject to task ownership checks. Replace concurrent stream consumption only after demonstrating equivalent structured concurrency. |

### 1. Make temporary collection access predictable

A call that returns a list currently transfers each element to the loop
body. Binding the result to a local first changes the access mode. Make
both forms read by default. Preserve single evaluation for calls, projections
and adapters. Reject a view that outlives the temporary. Check that an
explicit move from the element fails for a non-`Plain` value.

Audit the actual types selected by [collection_iteration](../strat/type_checker/loops.strat).
A [heap](../standard/collections.strat) has a cursor and no indexed element
operation. A temporary heap therefore needs an explicit cursor under the
proposed rules. Preserve its extraction order. Check named arrays separately
from the [conversion of plain list literals](../strat/type_checker/sequences.strat).
That conversion cannot decide the ownership policy for arrays.

### 2. Preserve explicit moves where possible

Start with `List[T]` for arbitrary `T`. Trace `Elements` with `Mode.Own`
through pattern binding, [MIR construction](../strat/mir/builder.strat),
move analysis, drop elaboration, constant evaluation and code generation.
Identify which operation transfers ownership of storage and which operation
records that a slot has been consumed. An induction variable alone gives
no authority to move out of a borrowed place.

For a sequential loop, establish that the consumed prefix has transferred
to the body and the loop owns the untouched suffix. Check the boundary
after extracting the element and before entering the body. Exercise empty
input, destructuring, zero-sized elements, `continue`, `break`, return,
propagated failure and panic under the existing cleanup rules. Compare
constant evaluation with execution. Preserve order, capacity where
observable, and the existing cost and allocation bounds.

For a concurrent loop, identify the owner before submission, after acceptance
and on rejection. Account for cancellation with tasks in flight. A count of
completed tasks cannot identify a consumed prefix when tasks finish out of
order. Require evidence of exactly one owner for every element at each
transfer.

Repeat the analysis for deque, map, set and their sorted variants where
supported. Check the relation between cursor order and indexed order,
including the representation of map entries. Record the decision for each
type and schedule. Keep the existing consuming path if counted lowering
would duplicate cursor storage management or require an unapproved Core
change. Removing explicit ownership syntax would need a separate language
decision and a demonstrated migration for its callers.

### 3. Replace stateful iteration only where the replacement suffices

For finite sequential cursors, try the ordinary source form with the
released compiler.

```text
var cursor = own items.cursor()
while mut cursor.next() is Some(item)
  decreases cursor.remaining()
{
  consume(own item)
}
```

A named cursor must resume at the next element after a break. Evaluate
cursor construction once. For channels, use `while channel.receive() is
Some(message)` for sequential consumption. [Messages.next](../standard/tasks.strat)
can run forever and has no remaining count.

#### Proof experiment

A decreasing measure proves progress. The [loop prover](../strat/prover/lowering/verify_loops.strat)
also relates `visited` to the initial sequence and the cursor suffix.
Ordinary `while` clauses lack `visited`. Prove the following examples
before migrating the rest of the compiler.

| Example | Claim to preserve |
|---|---|
| [Parser collection literals](../strat/parser/expressions.strat) | Moving keys and values preserves the sum of syntax sizes, including the mixed-literal exit. |
| [Lexer](../strat/lexer/root.strat) | The last consumed span bounds the tree count. |
| [Drop planning](../strat/mir/drops.strat) | Nested loop positions equal the respective consumed lengths. |
| [String printer](../strat/syntax/printer.strat) | Character traversal preserves the time bound. |
| [Generic moves](../integration-tests/prover/cost/loop_without_cost_clause_moving_generic_cursor_items_into_list_is_linear.strat) | Moving generic elements remains linear without a written loop cost. |

Try expressing conservation as the accumulated sum plus the sum of the
remaining model equaling the initial sum. Check the successful and failed
advance separately. Retain existing negative cost tests. Record added
invariants, ghost state, copies and allocations. Keep cursor iteration if
ordinary loops require widespread reconstruction of the same prefix proof,
weaker contracts or additional runtime work.

#### Concurrent stream experiment

[HTTP connection dispatch](../standard/http.strat) and
[HTTP/2 stream dispatch](../standard/http/two.strat) receive work while
earlier handlers are running. A sequential receive loop would serialize
handlers. A fixed worker limit changes admission and can block a handler
that depends on a later arrival.

Investigate one scoped channel operation built from the existing
[task primitives](../standard/tasks.strat). Demonstrate both dispatch sites
with the released compiler. Check borrowed captures, capability propagation,
ownership of rejected messages, cancellation of a blocked receiver and
joining all accepted tasks before releasing captures. Preserve HTTP shutdown
and the HTTP/2 ordering of response completion and outbound channel closure.

Use deterministic channel handshakes. Have the first handler wait for a
signal from the second while the input channel remains open. Separately
check closure with a handler still running, shutdown during receive and
[rejected iteration cleanup](../standard/system/tasks.tests.strat).
Audit early exits from concurrent loop bodies. A callback return has a
different target from an enclosing function return. Record any lost
`break`, `return` or `?` behavior as a language decision.

Retain concurrent cursor iteration if the task API cannot express these
semantics safely. Do not expose raw task handles or buffer an unbounded
stream to complete the migration.

## Implementation order

1. **Inventory and decide.** Classify uses by resolved iterable type,
   access mode, schedule, ownership transfer and proof obligations. Include
   inferred temporaries, named cursors, source strings in tests, `standard/`,
   `strat/`, `tools/`, the compiler corpus, integration runner, incremental
   scenarios, known defects, [GUIDE.md](../GUIDE.md) and `site/`. Record
   the examples above and the decision for each feature before bulk edits.
2. **Migrate callers under the release.** Land independently verifiable
   changes first. Bind a temporary to a local when both compilers must read
   it. Preserve moves without inserting deep copies. Keep existing syntax
   wherever the decision retains it. Check the release's installed standard
   library before relying on new contracts in compiler code.
3. **Obtain Core approval.** Submit the minimal programs, consumer evidence
   and smallest proposed change under [CORE.md](../strat/CORE.md) and
   [CORE_DECISIONS.md](../strat/CORE_DECISIONS.md). Obtain explicit lead
   approval before changing any meaning, invariant, variant or syntax
   document. Keep the existing form while any consumer needs it.
4. **Remove obsolete paths together.** Once no source construct needs a
   pull loop, apply the deletion checklist below in one buildable change.
   Preserve name resolution and invalidation. Record each retired test by
   name, its exact claim and the language decision that supersedes it.
5. **Verify both compilers.** Run focused checks for each change and push
   when ready so CI can start. Require the full bootstrap and self-proof
   before merging.

## Deletion checklist after the last pull loop

- **Frontend and Core.** Remove `Iteration.Cursor`, its invariant and the
  corresponding walk and specialization cases. Update the loop, termination,
  traversal and acceptance sections of the Core documents, including
  [CORE_SYNTAX.md](../strat/CORE_SYNTAX.md). Remove `advance`, cursor measure
  synthesis and cursor lender handling. Derive the element type from
  `iteration.element`. Remove the cursor-only mutable parameter from
  `bind_once` and `stable_place`. Preserve mutability for `mut` bindings.
- **Standard library identities.** Remove implicit cursor and next method
  selection, `has_remaining` and unused well-known identities after checking
  every consumer. Keep ordinary cursor APIs, `ListCursor` field protection,
  structural drop and `list_cursor_next`. Review the public `Messages` API
  separately before removing it.
- **MIR.** Replace `mir.Iteration` with a `LoopRange` record on `LoopHead`.
  Preserve `LoopElements`, iteration identity and collection loans. Remove
  cursor receiver extraction, pulled type inference and pull cases from
  visitors, moves, callee analysis, reception and tests.
- **Ownership.** Remove producer comparisons and the producer-only access
  offset in `Events`. Use lists of accesses directly if no other fields
  remain. Remove unused parameters from `OwnershipResult.tasks`. Preserve
  comparisons of distinct iterations, captured referents and sibling tasks.
  Update [OWNERSHIP.md](../strat/OWNERSHIP.md).
- **Proofs.** Remove `Loop.Cursor`, `Head.Pulled`, cursor evaluation, suffix
  assumptions and size-change cases. Remove `ListCursorModel` registration
  if unused. Preserve ordinary method contracts, counted `visited` and
  explicit `while` measures.
- **Execution.** Remove evaluator pull state, backend pull calls, element
  selection, task submission and boxing helpers used only by pull loops.
  Keep `free_box` for vacancy lowering. Check for empty modules and obsolete
  package dependencies.

## Regression and verification criteria

Keep [owned loop cleanup](../strat/pipeline/owned_loops.tests.strat),
order, cost, escape and race claims wherever the behavior survives.
Add one focused test per rejected form using `diagnostic.TypesCode.NotIterable`
or the integration prefix `types.not_iterable`. Test temporary evaluation
count, lifetime and access mode independently. Keep the
[prebuilt cursor edit scenario](../integration-tests/incremental/edited_bodies.tests.strat)
exercising the surviving cursor API.

Follow [AGENTS.md](../AGENTS.md) for package tests, edited standard library
modules, changed tools and documentation blocks. Use a checkout-built
compiler for targeted integration tests of new semantics and the edited
incremental scenario. Run the incremental suite if storage or invalidation
changes. Leave whole-library proofs and the full integration suite to CI.

## Independent work on parallel slices

Start with the [slice length regression](../integration-tests/known-defects/prover/concurrent_branches_keep_the_length_of_a_list_whose_slices_they_pass_mut.strat).
It uses a fork with two disjoint slices and can be fixed independently.
Trace region writes and the join in [verify_fork](../strat/prover/lowering/verify.strat).

Design cross-iteration disjointness separately. Require compatible accesses
for every pair of distinct in-range indices, including captured aliases and
read/write conflicts. Prove bounds and absence of overflow in endpoint
arithmetic. Test adjacent, empty and overlapping slices. Preserve the current
mutable element rule until the general proof covers it. Evaluate
`List.split_at_mut` against concrete callers after establishing slice lending
and length preservation.
