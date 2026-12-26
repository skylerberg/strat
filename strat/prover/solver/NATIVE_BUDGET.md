# Deterministic work limits for the native solver

## Decision

Run one deterministic search per native request. The global allowance determines
where computation stops. The query and the search strategy determine which
inferences the solver draws. Changing the price of a simplex pivot must leave
every decision before exhaustion unchanged, including decisions in speculative
arithmetic.

Keep the existing solver answers, request classes, Z3 fallback and countermodel
validation contract. Keep wall time out of search. This plan bounds charged work.
It makes no promise about elapsed time on a particular machine.

## Why change the solver

At revision `a710d6792e`, [solve](native.strat) starts a Full request with
4,000,000 units and a Reduced request with 200,000. An exhausted Full obligation
starts over with 8,000,000 units. The second search loses all learned clauses,
instances and model state. It also follows a different strategy.

- [Budget.lend](native/budget.strat) uses both the allowance and prior spending.
  [Schedule](native/schedule.strat) attributes intervening work to the previous
  pursuit and derives an arithmetic limit from the number of pursuits.
- `Search.examine_model` gives scaled bounds early priority for the first tenth
  of the allowance. The same theory also appears in `pursuits`.
- [Arithmetic](native/arithmetic.strat) can return a prefix of a product list.
  [Instantiation](native/instantiation.strat) can return a partial relevance map.
  [Propagation](native/propagation.strat) can report a settled assignment after
  simplex exhaustion. Callers cannot distinguish these results from completed
  work.
- Small scans can cost zero. Large traversals can run before the first charge.
  Existing [statistics](telemetry.strat) aggregate elapsed time across requests
  and omit native work. They cannot identify the operation that exhausted a
  particular request.

The migration must expose which proofs depend on the old search order, which
need more work, and which become cheaper when repeated work disappears.

## Contracts

### Logical trace

Fix the input query, assertion order and strategy, including local
arithmetic limits. Compare requests that differ only in their work allowance
or accounting rules. Include initial assertions, propagation, decisions,
inferences with premises, conflicts, backtracks, pursuit selections, arithmetic
scope and local stops in the logical trace. Compare stable term and literal
identities, independent of addresses, timing and worker order.

1. With the same accounting, the trace for a smaller allowance is a prefix of
   the trace for a larger one. A completed result at the smaller allowance
   remains identical at every larger allowance.
2. With different accounting, both traces agree through the last event common
   to their execution lengths. Two completed runs have identical traces and
   answers. A change to accounting alone cannot select a different lemma.
3. Record a completed logical event only after the operation succeeds.
   Exclude the exhaustion indication, accounting events and telemetry from the
   comparison. A terminal answer other than exhaustion is a logical event.

Changing the scheduler or a structural limit deliberately changes strategy.
Evaluate each such change separately. The prefix claim does not extend across
different strategies, reordered inputs or different solver backends.

### One global meter

Replace [budget.strat](native/budget.strat) with a remaining count, one
`Exhausted` error and one fallible mutation. The intended interface is

```text
Budget(remaining: UInt64)
Budget.spend(mut self, work: UInt64) -> Result[Unit, Exhausted]
Budget.spend_sum(mut self, first: UInt64, second: UInt64) -> Result[Unit, Exhausted]
Budget.spend_product(mut self, count: UInt64, unit: UInt64) -> Result[Unit, Exhausted]
```

If the charge exceeds the remaining count, fail before doing the work.
Otherwise subtract the charge. An exact fit succeeds. A completed proof needs
no extra unit to return. A zero charge is valid only for an empty batch.
Every potentially unbounded computation must encounter positive charges on
each cycle or consume a finite, prepaid batch.

`spend_sum` and `spend_product` compute the batch size with checked arithmetic
and delegate to `spend`. Only `spend` compares the charge with the remaining
count and deducts it. A batch size that exceeds `UInt64` exceeds every
allowance. Return `Exhausted` before mutation.
Split estimates into smaller charges where the cost depends on intermediate
results. Never wrap, saturate or manufacture a sentinel.

Construct the meter once at the request boundary. Remove `retry`, `lend`,
`charge`, exhaustion polling and all access to the count from search policy.
Derive consumed work at the reporting boundary from the initial and remaining
counts. Report a denied charge separately from work actually consumed.

Strat exposes internal fields throughout a package. Keep production reads and
construction in the budget module and audit references in review. Use the
existing package boundary. Avoid a new package solely for field visibility.
If shared solver code needs the meter, move its single definition to the
lowest common solver module. Keep shared logic and congruence independent of
native solver policy.

### One exhaustion boundary

Start metering before [translation](native/translation.strat). Cover universe
construction, definition elimination, initial assertions, the search loop,
countermodel construction, definition completion, symbol restoration and
[model validation](model.strat). The native request boundary in
[solve](native.strat) alone maps exhaustion to `Unknown.OutOfSteps`.
Preserve unsupported translation and completed saturation without a validated
model as incomplete answers. Preserve genuine backend errors.

Use `Result[T, Exhausted]` through fallible paths. Keep `Option` for ordinary
absence and logical variants for completed results. Propagate failure with
`?` before inspecting an optional result. Remove `Verdict.Exhausted`,
`Feasibility.Exhausted` and `Solution.Abandoned` once their callers migrate.
Do not catch global exhaustion to return an earlier proof, an empty collection,
a partial map, a settled event or a candidate model.

A failed global charge discards the entire request's mutable state. No rollback
is needed for that state. Never resume a partially mutated tableau or publish
a partially validated counterexample. Only completed contradictions yield
`Proven`. Only a model that satisfies every original fact and falsifies the
original goal yields `Falsifiable`. Keep [fallback](fallback.strat) responsible
for handling unknown answers.

## Search strategy

### Rotate pursuits

Replace the cost history and stable sort with one cursor into the existing
nonempty `pursuits` list. Start at the first declared pursuit. On each call
to `refine`, visit at most one full cycle, starting at the cursor. On the first
step, advance the cursor to the successor of its producer and return the step.
If all pursuits fail, leave the cursor unchanged and return no step. Use a
bounded traversal with explicit wraparound. Delete the schedule module if the
traversal fits directly in `refine`.

A continuously productive pursuit gets a turn within one cycle of successful
refinements. This guarantee applies only when search reaches `refine`. Measure
how often it does and how much work each visit costs. `Arrange` can issue a
decision, and `ScaledBounds` can rebuild a tableau for each inconsistent factor.
Keep all pursuits in one rotation.

Evaluate rotation with the existing declared order first. Then remove the eager
scaled bounds pass and `scaling_share`, leaving `ScaledBounds` seventh in the
rotation. Measure the effect of each change on the same queries. If coverage
regresses, test a change to the declared order separately and retain the
one-cycle fairness guarantee. Preserve the precedence of propagation,
contradiction detection and model correction.

### Bound speculation inside arithmetic

Keep the early examination of mentioned products and the pursuit that introduces
all products initially. Both are speculative. Give each examination one fixed
limit on relaxation rounds. A round begins immediately before
`known.solve(added, ...)` in [saturate](native/arithmetic.strat) and includes
the subsequent attempts until a result or a new batch of facts. Count rounds
locally. A final result in the last permitted round succeeds. If another round
is needed, discard the unfinished examination and return `Outcome.Abandoned`.
Keep this as the sole representation of a local stop. No other theory or meter
needs a cap field, a separate spending policy or a second error type.

A round can be expensive. Inside a single round, `known.solve` (simplex
pivots), `cuts.separate` inside `multiply_violated`, `projection.relate_factors`,
and `multiply_each` can each consume large work. Charge all inner operations
globally. Measure work per round and the proportion of requests that exhaust
inside the first round. If first-round exhaustion prevents other pursuits
from running, identify the dominant operation on the affected queries. Test
replacing the round limit with one structural bound on that operation, such
as a count of pivots, separation trials or candidate pairs. Compare coverage
and work on the same queries. Add a second limit only if measurements show
two independent failure modes and neither limit alone addresses both. Keep
all speculative limits independent of work accounting.

The final examinations in `finish_arithmetic` have no speculative limit. They
remain subject to global exhaustion. An abandoned examination supplies no
witness, split or refutation and cannot justify saturation. Preserve the
existing order of final scopes and the checks after adopting a witness.

Keep speculative mutations in the examination's own relaxation and collections.
Pass the world and formulas by view. Keep premise minimization separate from
discovery. Retain the existing finite pass over guesses initially. Each trial
uses the same examination policy as its caller. End minimization on local
abandonment and retain the last fully established refutation. Replace premises
only after a completed shorter refutation. Propagate global exhaustion even
during minimization. Measure trial cost and learned clause size before deciding
whether to remove minimization.

### Eliminate repeated computation

Remove the retry loop, its list of budgets and copies of the translated query
and universe needed only for restarting. Transfer ownership into one search.
Preserve the symbols and definitions needed to restore a countermodel.

Trace the two speculative sites and both final scopes on the same model.
First eliminate repeated product satisfaction checks and repeated completed
examinations where control flow proves identical inputs. Reuse a completed
result only if its scope, assumptions, valuation and required outputs still
match. Witness adoption, assignment changes and new facts invalidate that
argument. A capped attempt cannot replace a final examination. Prefer passing
an existing result down the current call chain. Introduce no cross-step cache.

## Measurements before strategy changes

Extend [telemetry](telemetry.strat) and the existing
[driver selection](../../driver/proof_backend.strat) with opt-in per-request
detail. Keep the existing census and differential report formats intact.
Collect native measurements at the native invocation, before fallback or
differential selection can replace the answer. Reuse the same native solve
implementation in every mode. Keep clocks, shared aggregation and file access
outside search. Accumulate observations per request and publish them once.
The ordinary path must avoid building traces or rendering queries for reports.

Keep Slice 1 telemetry lean and reusable across all six slices. Avoid building
elaborate temporary instrumentation solely for the retry and loan machinery
that Slices 2 and 3 delete. Record the following for each measured request.

- Identify the ordered query by a stable digest of its deterministic rendering,
  query kind and budget class. Retain multiplicity for repeated queries.
  Compare multisets when workers finish in different orders. Report unmatched
  inputs separately. Keep the rendering available only on demand for
  investigating mismatches.
- Record native outcome, elapsed native time, initial allowance, consumed work,
  logical step count and work by subsystem. Record the denied operation and
  charge when a spend fails. On the baseline, retain each attempt's outcome
  and total work to identify retry wins. Count loan work once.
- Count calls to `refine`. For each pursuit record visits, productive steps
  and work consumed during the visit. End attribution when the pursuit
  returns. Keep these measurements separate from subsystem totals.
- Count arithmetic examinations, rounds started, local abandonments and
  first-round global exhaustions by scope and phase. Separate speculative
  examinations, final examinations and minimization trials. For focused
  comparisons record work per round and the size of learned clauses.
- For differential runs, retain the corresponding Z3 outcome per query.
  For fallback measurements, distinguish native time from total request time.
  Do not infer a native success from a successful combined answer.

Keep full logical traces for focused tests and diagnosis only. Reuse the logical
event sites for counts. No production decision may read counters or timing.
Compare enabled and disabled runs for identical answers and trace order.
Measure instrumentation overhead separately.

## Work accounting

Charge the operation that performs the work. Prepay a known bounded scan or
copy once. Charge incrementally when the length or intermediate operand size
is unknown. Charge failed candidates and visits that produce no output.
A caller pays for its own traversal, never for a callee's already charged work.
Avoid adding a meter to constant-time helpers whose callers can prepay the work.

Use counts of visited elements for ordinary scans. Include operand sizes for
arbitrary-precision operations. Use the larger operand length for linear scans
and the product of operand lengths for schoolbook multiplication. Inspect the
actual division, normalization and large multiplication implementations before
choosing their estimates. Count small operands as real work. Express each
estimate directly in the code and verify its scaling with unit tests rather
than comments. Delete the corresponding flat weight or truncating divisor in
the same change, including `large_effort` in [linear.strat](native/linear.strat).

Audit the following paths in measured order of impact. Each row names the
work to bound and a failure that a focused test should expose.

| Path | Work to account for | Regression to exercise |
|---|---|---|
| Translation, universe, elimination, assertion encoding | Term visits, substitutions, introduced definitions and clauses | Initial assertions exhaust before the first search step |
| Clauses, branching, knowledge, propagation | Watch and literal scans, conflict analysis, trail restoration, all calls to `choose`, connective definitions | A long unsuccessful scan exhausts even when it yields no literal |
| Assignment, equality, congruence, cases | Member and operand visits, merge propagation, explanations, cycle detection, arrangement and case generation | A large traversal with few changes still costs work |
| Simplex, placement, linear forms, integer cuts | Row and coefficient scans, dependent updates, pivot substitutions, tableau copies, cut construction and feasibility checks | An interrupted repair cannot report feasibility, settlement or absence of a cut |
| Arithmetic, relaxation, definitions, projection, squares, scaled bounds | Candidate pairs, polynomial expansion, elimination, valuation checks, continued fractions and minimization | An interrupted product scan cannot produce a witness or a partial inference list |
| Matcher, quantifiers, instantiation | Candidate and equivalence class scans, substitution, support and truth evaluation | A failed match costs work and interrupted assessment exposes no partial map |
| Bits and rounding | Bit construction, expansion, comparisons and recursive limit computation | Exhaustion interrupts expansion before the result is published |
| Countermodel and evaluator | Candidate construction, definition evaluation, restoration, fact and goal evaluation | Exhaustion during validation never yields a counterexample |

For shared traversals in `prover.congruence` and `model.strat`, first remove
avoidable revisits of identical subproblems. Include binding environments in
the identity where required. Prepay from input sizes only when they bound the
traversal. Otherwise expose incremental work through the existing traversal,
using a fallible visitor where necessary. A merge delta or explanation length
alone cannot bound the work of finding it. Do not duplicate a shared algorithm
inside the native solver to meter it.

Use profiling to order the audit. For every input-dependent traversal, including
those absent from the measured corpus, identify the prepaid bound or the
incremental charge that covers it. Test a shared expression with repeated
operands during model validation. Verify that the meter covers repeated visits
or that evaluation reuses the result under the same bindings.

## Delivery sequence

Each slice must build and retain its tests. Keep strategy changes separate from
changes to the cost model. Record the revision and measurements after each
slice so a lost proof can be attributed to a particular change.

1. **Establish the baseline.** Add per-request observations and focused trace
   comparisons. Preserve both attempts and all existing strategy decisions.
   Capture native outcomes, retry wins, timing distributions and expensive
   failures. Confirm that telemetry leaves behavior unchanged.
2. **Separate strategy from accounting.** Introduce rotation, remove eager
   scaling, then replace loans and waste tracking with the arithmetic round
   limit. Commit and measure each change separately. Use the existing global
   meter throughout this slice. Keep global exhaustion distinct from local
   abandonment during the transition. Compare completed traces with ample
   allowance. Defer strict interruption claims until slice 4.
3. **Run once.** Remove retry and restart copies. With the old cost model,
   compare one run at the first allowance, the former retry allowance and the
   former combined allowance on retry-sensitive obligations. Use the smallest
   measured allowance that preserves coverage as a provisional value. Check
   comparisons separately because they also use Full. Remove redundant
   examinations only where the input equivalence is established.
4. **Make exhaustion explicit.** Replace the old meter and migrate all existing
   charge sites and callers together. Follow simplex through propagation,
   placement, cuts and relaxation. Follow arithmetic, matching and scaling
   through `Search`, including `state`, `guess`, case analysis, adoption and
   completion. Include the request boundaries and validation. Update test
   constructors and preserve the incremental matcher effort test. Delete old
   polling, silent exits and redundant variants. Establish the trace and
   boundary tests before repricing work.
5. **Close accounting gaps.** Migrate one row of the audit at a time. Start
   with the largest measured sources of uncharged or mispriced work. Compare
   completed traces before and after each change using ample allowances.
   Revisit expensive algorithms before increasing their allowances. Finish
   when each unbounded path has a positive charge or a prepaid finite bound.
6. **Calibrate and verify.** Freeze strategy, select the two global allowances
   from the new measurements and run differential checks. Publish the outcome
   transitions, performance distributions and remaining limitations with the
   change. Remove temporary measurement switches and obsolete test fixtures.

## Tests and acceptance criteria

Use small deterministic programs and exact assertions in the owning module.
No trace dumps, random permutations or timing assertions belong in unit tests.
Retire the old scheduler claims that the least expensive pursuit runs first
and that a pursuit pays for subsequent work. Replace them with the rotation
contract. Retain declared order for the initial traversal. No Strat language
semantics change.

- Test an exact fit, one unit too little, a denied batch without mutation,
  an overflowing sum, an overflowing product, and an empty batch. Check failure
  before side effects.
- Test cursor wraparound, an unproductive pursuit before a productive one,
  a complete unsuccessful cycle and two continuously productive pursuits.
- Test local abandonment with global work left, completion on the final
  permitted round, global failure inside that round, and a final examination
  after an abandoned speculative attempt. Test both stop conditions during
  premise minimization.
- Compare two executions of a query that produces inferences and backtracks.
  Require a nonempty proper prefix at a selected smaller allowance. Repeat at
  the exact cost of completion and one unit below it. Compare events directly
  and report the first difference. Check a validated countermodel separately.
- Exercise an accounting change by charging extra work at a selected operation
  in a test fixture or by comparing instrumented revisions on identical inputs.
  Require identical completed traces, including the speculative decisions.
  Avoid a second production pricing implementation.
- Retain the matcher test that reading a new term costs the same after five
  or fifty earlier terms. Preserve the requirement that this work is positive.

Run `strat test -C strat/prover` for prover changes and
`strat test -C strat/driver` when the driver changes. Test any changed tool in
its own package. For native measurements, build the compiler from the checkout
using the [repository instructions](../../../README.md). Use the built compiler
for both native and differential runs. The installed release alone exercises
its own solver.

For example, from the repository root after building the toolchain, use a
focused package and a separate empty database for each mode.

```sh
status=0
for mode in native differential
do
  database="$(mktemp -d "$PWD/_build/native-budget.XXXXXX")" || exit 1
  STRAT_DATABASE="$database" STRAT_SOLVER="$mode" \
    STRAT_SOLVER_STATS="$database/report.tsv" \
    _build/toolchain/bin/strat check -C strat/prover || status=1
  printf '%s report in %s\n' "$mode" "$database"
done
exit "$status"
```

Inspect both reports and command results. Native-only runs can expose
undecided queries that fallback normally resolves. Use CI for full compiler
and standard library measurements. Arrange explicit baseline and candidate
report collection there. Ordinary successful CI alone supplies no comparison.
Keep full standard library proofs and the full integration suite off the
development machine.

### Choosing limits

Use the same ordered queries, machine class, worker count and build settings
for paired measurements. Include retry wins, expensive failures, ordinary
successes and frequently undecided comparisons. Reserve independent queries
for validation. Treat observations from different revisions or machines as
separate samples.

First select the simplest structural limit that preserves the required
native results without repeated expensive speculative failures. Measure the
effect on final examinations and minimization. Then freeze that strategy.
Use completed work counts under a generous allowance to estimate coverage
at smaller allowances. An exhausted run gives only a lower bound on the cost
of completion. Rerun the proposed allowances to confirm the estimates.

Report obligations, comparisons and refutations separately. Within each,
separate proven, falsifiable, incomplete and exhausted requests. Report counts,
total time, median, p95, p99 and maximum latency with sample sizes. Inspect
the worst elapsed times at comparable work counts and the largest changes in
fallback time. Use this evidence to improve accounting. Do not fit a universal
work-per-millisecond constant.

Accept the change only after the following checks.

- No contradictory definitive answers in differential runs. Inspect each
  native proof that Z3 leaves undecided. Differential agreement alone cannot
  establish soundness.
- Account for every lost native proof or validated counterexample by query,
  even if another query improves or fallback succeeds. Preserve baseline
  definitive results unless a specific tradeoff or correction is reviewed.
- Explain material regressions in tail latency, failed-request cost and total
  fallback time. Present coverage and latency together before accepting any
  tradeoff. Record the chosen allowances, structural limit and evidence.
- Verify one search per request, no policy reads of work counters, no ignored
  spending failures and no partial result after global exhaustion. Confirm
  that normal runs retain no detailed traces.
