# Simplifying for loops

## Implementation decision

Indexed temporaries now use the same read access as named collections.
Explicit ownership iteration, cursor iteration and concurrent dispatch
retain their existing lowering. The following experiments with the released
compiler ruled out deleting `Pull` in this change.

| Experiment | Result |
|---|---|
| Generic list moves | The explicit cursor loop proved the linear time bound without a loop cost clause. |
| Drop planning | Both nested loops passed with invariants equating the original length to the index plus the remaining count. |
| Lexer | The loop passed after saving the original model and relating its suffix to the cursor model. |
| Parser | The prover could not preserve the sum of emitted and remaining syntax sizes for either list or map literals. |
| Printer | The explicit character loop with a remaining-byte measure lost the linear time proof. |
| Channel dispatch | The callback accepted by `spawn` cannot use the handler's `Granted` capability or the receiver's `run_forever`. Both attempts produced `capabilities.lambda_uses`. |
| Concurrent moves | Passing a captured string as an owned argument from the task produced `ownership.not_owned`. Returning a closure borrowing a local produced `ownership.view_escapes`. |

The compiler still needs cursor proofs and task ownership transfer.
The remaining steps below describe the conditions for revisiting those
decisions. The deletion checklist is deferred.

## Original proposal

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
| `for x in own items` | Keep the current cursor path unless the migration in section 2 succeeds. Preserve existing owned array behavior. |
| `for x in cursor` | Use an explicit advance in a sequential `while` loop if the proof migration succeeds. |
| `concurrent for` | Apply the same counted domain rules, subject to task ownership checks. Replace concurrent stream consumption only after demonstrating equivalent structured concurrency. |

### 1. Make temporary collection access predictable

Previously a call that returned a list transferred each element to the loop
body. Binding the result to a local first changed the access mode. Both
forms now read by default. Preserve single evaluation for calls, projections
and adapters. Reject a view that outlives the temporary. Check that an
explicit move from the element fails for a non-`Plain` value.

Audit the actual types selected by [collection_iteration](../strat/type_checker/loops.strat).
A [heap](../standard/collections.strat) has a cursor and no indexed element
operation. A temporary heap therefore needs an explicit cursor under the
proposed rules. Preserve its extraction order. Check named arrays separately
from the [conversion of plain list literals](../strat/type_checker/sequences.strat).
That conversion cannot decide the ownership policy for arrays.

### 2. Decide whether to retire cursor-backed ownership iteration

Choose between keeping the existing cursor lowering for `for x in own items`
and retiring that syntax for cursor-backed collections. Keep it by default.
Do not add a counted move path to `Elements`. That would give the compiler
a second implementation of partial consumption and cleanup alongside
[ListCursor](../standard/list.strat).

Retirement requires both of the following demonstrations.

- **Sequential consumption.** Pass the proof experiment in section 3.
  Use read iteration where the body only reads or copies `Plain` values.
  For actual moves, use an explicit cursor. Preserve the extraction order
  of each collection, including heaps. Check empty input, destructuring,
  zero-sized elements, `continue`, `break`, return, propagated failure and
  panic against the existing cleanup rules. Compare constant evaluation
  with execution. Preserve observable capacity and cost bounds.
- **Concurrent consumption.** Demonstrate that
  [a task can take ownership of a list element](../integration-tests/codegen/concurrent/a_concurrent_loop_takes_the_elements_of_a_list.strat)
  and suspend while other tasks run. A sequential `while` loop cannot
  replace this behavior. Check that the producer drops a rejected element
  exactly once and releases the unsubmitted suffix. Check cancellation
  with accepted tasks still running. The channel experiment alone cannot
  establish these claims for owned collections.

If either demonstration fails, keep the current syntax and lowering.
Record the failed claim before considering any narrower language change.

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

First test borrowed captures with the released compiler, before changing
either dispatcher. Build a minimal scoped channel operation inside
[standard.tasks](../standard/tasks.strat) using the internal `spawn` and
`join` primitives. Pass a handler with the HTTP/2 signature
`fn(own Arrival) can Granted` that borrows a caller local. Invoke it from
a task that also uses `admission` and `drained`. The caller closes
`outbound` after the group joins.

`spawn` takes `work: own fn(UInt64)`. [Moving the function](../GUIDE.md)
preserves its capture dependencies. Verify that all accepted tasks can
use the borrowed bindings until the join and that the caller regains
access afterward. Include a negative test for an escaping borrow. Check
that the handler can receive an owned message and use its granted
capabilities through the task callback. If this requires a compiler
exception, exposed task handles or unchecked lifetimes, stop the
experiment and retain concurrent pull iteration.

Then demonstrate both dispatch sites. Check ownership of rejected messages,
cancellation of a blocked receiver, HTTP shutdown and the HTTP/2 ordering
of response completion and outbound channel closure.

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
For each form rejected as non-iterable, assert the diagnostic at the
iterable expression. [The checker](../strat/type_checker/inference_diagnostics.strat)
maps `InferenceDiagnostic.NotIterableLoop` to
`diagnostic.Code.Types(diagnostic.TypesCode.NotIterable)`. Use the
[integration prefix](../strat/support/diagnostic.strat) `types.not_iterable`.
Test temporary evaluation count, lifetime and access mode independently.
Keep the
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
