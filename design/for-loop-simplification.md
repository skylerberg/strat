# Lower cursor iteration to ordinary MIR control flow

## Implementation

Core retains the source iteration for verification. A cursor lowers to
a `While` with a call and an option switch. A counted producer uses the
same `For` as a sequential loop. The [MIR](../strat/mir/mir.strat) adds
one terminator, `Submit`, with separate acceptance and rejection edges.
`Fork` owns the join and numbered exits for both fixed branches and
producers. `TaskEnd` replaces `BranchEnd` for all outlined bodies.

The [ownership rules](../strat/OWNERSHIP.md) describe the transfer.
Map, set, heap and UTF-8 cursor advances now declare `views in self`
so ordinary calls preserve views carried by their contents. The
[backend](../strat/backend/lowering/tasks.strat) selects the task
argument representation from its shape. Integer arguments travel in
the scheduler word. Other arguments use the existing payload transport.

The following design records the original constraints and acceptance
criteria for this replacement.

## Starting point

Indexed temporaries now use the same read access as named collections.
Explicit ownership iteration, cursor iteration and concurrent dispatch
retain their existing lowering. The following experiments with the released
compiler explain why the source-level migration stopped.

| Experiment | Result |
|---|---|
| Generic list moves | The explicit cursor loop proved the linear time bound without a loop cost clause. |
| Drop planning | Both nested loops passed with invariants equating the original length to the index plus the remaining count. |
| Lexer | The loop passed after saving the original model and relating its suffix to the cursor model. |
| Parser | The prover could not preserve the sum of emitted and remaining syntax sizes for either list or map literals. |
| Printer | The explicit character loop with a remaining-byte measure lost the linear time proof. |
| Channel dispatch | The callback accepted by `spawn` cannot use the handler's `Granted` capability or the receiver's `run_forever`. Both attempts produced `capabilities.lambda_uses`. |
| Concurrent moves | Passing a captured string as an owned argument from the task produced `ownership.not_owned`. Returning a closure borrowing a local produced `ownership.view_escapes`. |

Those results rule out migrating the source programs to ordinary loops and
callbacks. They leave open a smaller change to the execution model. Core
already contains the checked advance. MIR can emit that call in an ordinary
loop header. The prover can still use the source loop's inductive semantics.

## Merge contract

**Replace both sequential and concurrent pull lowering in one change.**
The steps below define the editing order inside one worktree. No intermediate
representation, helper or preparatory refactor ships independently. The
first production edit removes `mir.Iteration.Pull`. Compile errors identify
the remaining consumers. Remove each old implementation as its callers
move. Push the complete replacement for CI. Review the entire diff together.

| Behavior | Sole implementation after the change | Must disappear in the same diff |
|---|---|---|
| Advance a cursor | A direct call and an option match in the MIR loop header | Implicit calls on loop terminators, evaluator pull state and backend calls to advance |
| Iterate a range or indexed collection | The counted MIR loop and the existing counter arithmetic | The second counter loop in concurrent task lowering |
| Run an iteration concurrently | A scoped producer submits an argument to one outlined task body | Both backend producer loops and the concurrent schedule on counted loops |
| Track effects | Ordinary call effects, region membership and task argument transfer | Pull header maps, synthetic cursor reads, implicit element initialization and header access offsets |
| Prove a source loop | The existing Core loop and ownership facts from the new MIR | No proof rule changes |

Do not add a compatibility reader, feature switch, second builder, shadow
Core tree, separate interpreter or pass that rewrites old MIR into new MIR.
Use the baseline commit for comparisons. A failed feasibility check leaves
the baseline in place. If only a smaller change proves viable, write down
the complete deletion it enables and review that scope separately before
landing anything. A smaller change that still needs both producers fails
this plan.

## Fixed boundaries

- Preserve the public language, including explicit `own`, temporary reads,
  `mut`, array behavior, named cursor resumption, `visited`, default measures,
  early exits and `concurrent for`. Leave both HTTP dispatchers unchanged.
  No new public task API, iterator protocol or scheduler capability.
- Keep [Core](../strat/CORE.md), its [decisions](../strat/CORE_DECISIONS.md)
  and [syntax](../strat/CORE_SYNTAX.md) frozen. Keep `Iteration.Cursor(next)`,
  its invariant, node identities, origins, receiver place, substitutions,
  grants, walkers, specialization and dependency traversal. A missing Core
  obligation goes to the lead with a reproducer before any form change.
- Keep cursor types, `ListCursor.next`, its model and intrinsic, structural
  destruction of the suffix and hidden-field protection. Removing an
  execution strategy does not remove the resources it manages.
- Preserve the pipeline. The [prover](../strat/prover/lowering.strat)
  consumes MIR ownership facts. Build the final MIR before ownership.
  Verify the original Core against those facts. No downstream phase looks
  up syntax or asks the type checker to reconstruct a call.
- Keep reflective loops, quantifiers, static fork semantics, range bounds,
  indexed borrowing and iteration-based partitioning. Arithmetic proofs of
  disjoint slices and the fork slice-length defect remain separate work.

## Feasibility review before production edits

Trace these cases through the existing builder, move analysis, verification
and task outlining. Record the baseline claims in focused tests where
coverage is missing. Use small examples in the worktree to test uncertain
obligations. Discard exploratory code before the final diff.

1. Compare a named cursor loop with a direct `next` call followed by a
   `Some` match. Identify the exact receiver mutation, the body loan and
   the dependencies of a yielded view. Check exposed and erased views.
   A plain call must carry the same dependencies without a cursor-specific
   override in ownership.
2. Trace an owned nested list through a successful advance, a partially
   moved tuple, a second advance and exhaustion. Identify the initialized
   places on every edge. A moved payload must leave no live copy in the
   option. A failed match must never initialize the binding.
3. Trace a counted task, a mutable element task and an owned channel task.
   Draw the producer and worker regions, argument owner, capture interval,
   cancellation target and join for each. Show how the existing scheduler
   receives the same word and the same capability records. Check an
   enclosing task with a nested concurrent loop and a nonlocal return.
4. Compare the changed places seen by the prover for a cursor initialized
   after an unrelated assignment. The loop must include the advance and
   exclude the assignment. Check that producer and worker writes appear
   under the original loop ID without duplicate logical iterations.

Stop if the only way to satisfy a claim is to keep an implicit advance,
reinstate a private cursor protocol, weaken a proof, copy an owned element,
serialize handlers or expose a raw task handle. Record the first failing
program and the responsible pass. Do not leave a partial replacement.

## One replacement, in dependency order

### 1. Remove the implicit operation from MIR

In [mir.strat](../strat/mir/mir.strat), remove the entire `Iteration` sum
and its invariant. Put a plain range record with `start`, `stop` and
`is_inclusive` on `LoopHead`. Keep the counter local, optional
`LoopElements`, body, successor, source node and origin. Remove the schedule
and move its worker-local interval and resumption to the group that owns
them. Inline `LoopInfo` if it merely forwards the node and origin.
`IterationEnd` advances a counted loop only. A cursor backedge is a
`Goto` to the existing `While` header.

Replace the concurrent loop schedule with a structured group around an
ordinary producer. The group owns exactly one producer region and one
outlined worker region for a dynamic loop. Use the existing group identity,
task identity, numbered exits, winner and resumption machinery. Keep static
fork branches and their results. Share group entry, cancellation and join
with forks wherever the semantics agree.

The following pseudocode describes control flow and ownership.
Represent each fact once in MIR. Prefer existing terminators and region
ends where their successor rules match.

```text
evaluate iterable or bounds once
open group and prepare worker captures once
    producer
        counted header or ordinary while header
        exhausted -> join
        ready -> submit argument
            accepted -> producer cleanup -> next iteration
            rejected -> producer cleanup -> join
    worker(argument)
        bind source pattern
        execute body
        normal completion or continue -> finish task
        nonlocal exit -> existing cancellation and resumption protocol
join all accepted tasks
release group captures and resume the selected exit or fall through
```

Submission needs a typed argument, an owning group, and accepted and
rejected continuations. The worker entry owns a distinct parameter.
Attach worker metadata to the group once. A submit site must not carry
a cursor, a callee for `next`, range bounds or a duplicate task body.
Use the existing static relationship between a task and its group. No
first-class handles, registry of producers or general scheduling framework.

Distinguish executable edges from analysis edges. Submission continues in
the producer. The worker is an outlined region, never an inline successor
that must finish before the producer can continue. Analysis must see its
input, its effects and all resumption paths. Check direct successors,
dataflow targets, region nesting, entry blocks, renumbering, reachability,
task enumeration and nested group lookup. Retire every branch that derives
a group from a concurrent `For`. A worker exit cannot double as a counter
backedge.

### 2. Emit one producer for each iteration strategy

Change [builder.strat](../strat/mir/builder.strat) at the statement use
sites. Factor the existing guarded-loop construction only as far as needed
to share scope entry, failure cleanup, backedges and exit targets. The
ordinary `while` and cursor builders must use that implementation immediately.

- **Cursor.** Evaluate the existing initializer once outside the header.
  Advance the original place for a named cursor. Lower the checked
  `next` expression through normal call lowering exactly once per attempt.
  Match the returned option through normal variant selection and payload
  projection. Use the checked result type and the existing owning pattern
  binder. Never infer a substituted payload from the loop variable alone.
- **Counted.** Keep `lower_range_bounds` and `lower_elements_bounds`.
  Evaluate bounds in source order once. Keep exclusive and inclusive
  endpoints, empty ranges, maximum integers and character surrogate
  skipping. Keep the collection loan alive through the last use. For
  concurrent indexed iteration send the position and select the element
  inside the worker. Preserve `Selection.Iteration` and the source node
  that partitions mutable elements.
- **Body.** Sequential success enters the body directly. Concurrent success
  submits the position or owned payload. Bind the concurrent pattern in
  the worker. Never capture the producer's reusable option slot. Allocate
  the worker parameter and private locals separately from producer locals.
  Keep the original loop ID and the single `LoopEnd` at the source body
  boundary, including for nested tasks.
- **Loans and cleanup.** End the transient mutable receiver borrow after
  the call. Preserve the existing restriction on advancing a cursor during
  its sequential body with the existing loop loan where needed. End it
  before the next attempt. Release guard temporaries on both edges.
  `continue` takes the normal cleanup path. `break`, return and `?` must
  skip the next call. Break leaves a named cursor at its unconsumed suffix.

Delete `cursor_receiver` when the call and loan use the checked place
directly. Remove the construction of a second callee, synthetic pulled
part and special binding path. Delete `Typing.find_pulled_type` and the
`For` result fixup in [typing.strat](../strat/mir/typing.strat). Check
hidden views through ordinary call result typing. Remove terminator callee
discovery and settlement from [callee.strat](../strat/mir/callee.strat)
and [reception.strat](../strat/mir/reception.strat). Preserve ordinary call
visibility to specialization, reachability and code generation.

### 3. Make ordinary effects sufficient for ownership and proofs

In [moves.strat](../strat/mir/moves.strat), remove the pull receiver
request, the pulled part in `held_on_entry` and the synthetic cursor
read in `ExposedReads.record_iteration`. Drop its unused source parameter.
Preserve the counter definition and the normal reads of the receiver.
An option payload becomes initialized on the successful match only.
A worker parameter becomes initialized on acceptance only.

Rework `list_reads_beside`, [task accesses](../strat/mir/task_accesses.strat)
and [referents](../strat/mir/elaboration/referents.strat) together.
Derive private locals from the worker allocation interval. Reuse that
classification in [elaboration](../strat/mir/elaboration.strat), ownership
and outlining. Remove `LoopHead.owns_local` and every assumption that the
counter starts the worker's private interval. A private binding can still
refer to shared storage. Preserve reads beside concurrent writes, including
reads in nested tasks and through captured callbacks.

In [ownership](../strat/ownership/root.strat), delete the `Pull` case in
`finish_block` that assigns the cursor's dependency summary to `head.part`.
Keep cancellation return transfer. Derive payload dependencies from the
ordinary call and projection. Check the worker parameter at transfer.
Preserve the rejection of a pulled payload containing borrows when the
producer can invalidate them. A mutable element selected by a worker
through its unique position keeps its existing partition proof.

Replace the producer comparison in `OwnershipResult.tasks` in the same
edit. Compare the effects that can recur during production with outstanding
worker effects. Compare separate workers with each other. Include aliases,
lenders, capabilities, nested work and captured referents. Exclude setup
before the group opens and operations after join. Use the producer's own
blocks without recursively charging the worker's effects to the producer.
Keep static sibling comparisons. Remove `Events.terminator`, its saved
offset and the wrapper if only the access list remains. Remove unused
parameters only after the transfer checks have a home. Update
[OWNERSHIP.md](../strat/OWNERSHIP.md) to name these boundaries.

In `RegionTree`, delete `pull_headers`, its construction and the prepass in
`list_changed_places`. Remove the pull case in `note_terminator_changes`
and its unused arguments. Keep winner and cancellation slot writes.
In [places.strat](../strat/prover/lowering/places.strat), ensure
`list_body_regions` and `collect_body_region_writes` see the producer and
worker together for the original logical iteration. Distinguish that
aggregate from the separate sets used for race detection. Register the
source task once. Do not let a second insertion overwrite its effects.
Keep the [loop verifier](../strat/prover/lowering/verify_loops.strat),
`Loop.Cursor`, `Head.Pulled`, `ListCursorModel`, `visited` and size-change
analysis. Check that a single normal call in MIR does not cause a second
symbolic advance or a second cost charge.

### 4. Assign exactly one owner at every submission boundary

Use one transfer rule. Submission consumes the argument on both outcomes.
The submission implementation disposes of a rejected owned argument.
Producer cleanup handles the remaining temporaries and cursor. Never emit
both a rejection drop and a producer drop for the same payload.

| Boundary | Owner and required cleanup |
|---|---|
| Before advance | The original place or the loop's local cursor retains the suffix. |
| Successful advance | The option owns the payload until extraction. The cursor has advanced once. |
| Before submission | The producer owns the extracted value. A failure before transfer uses ordinary cleanup. |
| Accepted | The worker owns the argument. The producer can advance without touching its storage. |
| Rejected | Submission destroys the argument and releases its box once. Production stops without another advance. |
| Normal completion or continue | The worker drops its remaining locals and completes independently. |
| Cancellation or nonlocal exit | Preserve the winning exit and its dependencies. Wait for accepted tasks, dispose of losing results and release captures after join. |
| Exhaustion or break | No additional advance. Drop only the suffix owned by the loop. A named cursor remains usable. |

Test the race between rejection and another task winning cancellation.
Check a blocked channel receive, zero-sized payloads, values larger than a
word, nested owned fields and an unsubmitted suffix. Retain the current
panic behavior. Do not infer which elements moved from task completion
order. No per-element flags or collection copy may replace transfer.

### 5. Remove execution paths and their supporting state

**Evaluator.** In [root.strat](../strat/evaluator/root.strat), delete
`Evaluator.eval_pull_next`, `LoopIterationState.PullLoop` and both dispatch
arms. Cursor loops use ordinary calls, option selection and backedges.
Keep integer and character range state and the list cursor intrinsic.
Reject concurrent groups through the existing constant-evaluation rule.
Remove imports used solely by the deleted helper.

**Sequential backend.** In [bodies.strat](../strat/backend/lowering/bodies.strat),
delete `pull_iterations`, the strategy match and the empty counter case in
`Flow.end_iteration`. Make `Iterated.counted` unconditional or inline the
counter fields. Keep vacancy handling on repeated edges. Remove
`ends_task` and the worker-specific interpretation of `IterationEnd`.
Replace the schedule dispatch in `end_block` with counted lowering and
the group lifecycle. Preserve static fork result slots and resumption.

**Concurrent backend.** In [tasks.strat](../strat/backend/lowering/tasks.strat),
delete both `Spawner.spawn_pulled` and `Spawner.spawn_counted`. Their loops
now exist in MIR. Factor the existing group code at open, submit and join
so static and dynamic work share the scheduler calls. Delete the old
all-at-once dynamic dispatch in `run_group`. Prepare captures once per
group. Replace `Work.loop_block` and the lookup of `head.part` with the
worker's actual parameter. Remove the iteration strategy test at receipt.
Keep the counted position in the existing word representation. Keep
zero-sized and boxed argument handling for owned payloads. The transport
decision belongs at argument transfer and receipt. It must never select
an iteration strategy, run a loop or inspect the source collection.

**Shared helpers.** Remove `calls.pull` from [calls.strat](../strat/backend/lowering/calls.strat)
and implicit call discovery from [mentions.strat](../strat/backend/lowering/mentions.strat).
Delete `Pulled`, `select_pulled` and the option-specific `locate_element`
from `iterations.strat`.
With one remaining range consumer, move range setup into counted lowering
and remove the module if it has no independent responsibility. Preserve
[expansion](../strat/backend/expansion/root.strat) payload transport and
its tests while callers exist. `free_box` also serves vacancy lowering.
Keep unrelated buffer indexing and register coalescing.

## Evidence required for merge

The language decision is **execution lowering only**. Retire no source
behavior or diagnostic. Replace tests that construct the retired MIR in
the same diff. Record the exact old structural claim and the replacement
assertion in the PR. Use small inputs, one claim per test and exact facts.

| Area | Required evidence |
|---|---|
| [Builder](../strat/mir/builder.tests.strat) | One reachable advance call site in the header, a backedge to that header, a clean exhaustion edge and no duplicated iterable construction. Assert the worker is outside the producer backedge. |
| [Region writes](../strat/mir/mir.tests.strat) | Replace the synthetic pull-header fixture. Include the cursor mutation and a body write. Exclude the preceding assignment. Check nested regions and lambdas separately. |
| [Moves](../strat/mir/moves.tests.strat) and [drops](../strat/mir/drops.tests.strat) | Replace the assumed initialized pull part with a matched payload. Check one drop for an unused value, none after transfer and none on exhaustion. Preserve targets through branch splitting and renumbering. |
| [Elaboration](../strat/mir/elaboration.tests.strat) and [storage](../strat/backend/lowering/storage_regions.tests.strat) | Private flags start in the worker, shared flags at the owning scope. Check rejection and nested cancellation with a live capture. |
| [Prover](../strat/prover/lowering/places.tests.strat) | Update range fixtures. Prove the original lexer, parser, printer, drop planning and generic move examples without new clauses. Keep negative termination, invariant and cost cases failing with the original codes. |
| [Evaluator](../strat/evaluator/root.tests.strat) and [pipeline](../strat/pipeline/owned_loops.tests.strat) | Compare constants and execution for order, exhaustion, early break and resumption. Preserve destructuring, nested return, propagated failure, panic and cursor field protection. |
| [Concurrent ownership](../integration-tests/ownership/ownership.data_race-a_concurrent_for_body_cannot_read_the_cursor_that_the_loop_advances.strat) | Preserve the producer race diagnostic. Exercise a captured alias, conflicting workers, independent mutable elements and legal reads after join. |
| [Owned tasks](../integration-tests/codegen/concurrent/a_concurrent_loop_takes_the_elements_of_a_list.strat) and [rejection](../standard/system/tasks.tests.strat) | Use handshakes to show a second task can start before the first completes. Check rejected payload and suffix destruction with observable resource releases. |
| [HTTP](../standard/http.strat) and [HTTP/2](../standard/http/two.strat) | Keep handlers concurrent while input remains open. Check blocked receive cancellation, shutdown and outbound closure after the last response. Use deterministic synchronization without timing thresholds. |

## Final deletion audit and rollout

1. Inspect the production diff by package. For every added variant, field,
   helper and dispatch arm, identify the deleted responsibility and all
   former callers. Report added and removed production lines separately
   from tests and documentation. Reject a second implementation even if
   the line count falls. If the replacement increases production code,
   explain the remaining complexity and simplify before seeking approval.
2. Search the entire tree including fixtures, tools and documents. These
   searches should have no implementation matches in the indicated scope.

```sh
rg -n 'mir\.Iteration\b|pull_headers|find_pulled_type|cursor_receiver|PullLoop|eval_pull_next' strat tools -g '*.strat'
rg -n 'iteration: Iteration\.(Pull|Range)' strat/mir -g '*.strat'
rg -n 'spawn_pulled|spawn_counted|pull_iterations|select_pulled|calls\.pull|ends_task|\.loop\.schedule' strat -g '*.strat'
rg -n '\bPull\b|\bPulled\b' strat/mir strat/ownership strat/evaluator strat/backend/lowering -g '*.strat'
```

3. Read every surviving producer backedge and scheduler submission site.
   Search for renamed equivalents, obsolete parameters, optional fields
   with one reachable case, unused grants, imports and empty files.
   Confirm that normal calls alone discover `next`. Check that the native
   backend contains one counted loop implementation and no option decoding
   for iteration. Core range constructors, prover `Pulled` and unrelated
   register allocator uses remain valid.
4. Follow [AGENTS.md](../AGENTS.md). Use the release to test each changed
   compiler package from the repository root. Expect MIR, ownership,
   evaluator, backend lowering and prover. Include other packages only
   as changed. Build the checkout compiler for targeted execution tests.
   Run the affected ownership, cost, cursor, range and concurrency cases
   through the integration runner. Use the edited standard test modules
   with proofs skipped. Check the [prebuilt cursor edit](../integration-tests/incremental/edited_bodies.tests.strat)
   with the checkout compiler. Run the incremental suite if persistence or
   invalidation changes. Leave the full integration suite and whole-library
   proofs to CI.
5. Push the complete diff when ready, even if local tests still run.
   Have independent reviewers audit ownership and cleanup, proof effects,
   and remaining duplication. Require bootstrap, self-proof and all
   applicable CI checks. If a blocker requires restoring an old path,
   withdraw the replacement as a unit. Never merge a fallback or leave
   deletion for a follow-up.
