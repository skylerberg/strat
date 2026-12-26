# Deterministic work limits for the native solver

## Decision

Run one deterministic search per native request. The global allowance determines
where computation stops. The query and the search strategy determine which
inferences the solver draws. Changing the price of a simplex pivot must leave
every decision before exhaustion unchanged, including decisions in speculative
arithmetic.

Keep the existing solver answers, request classes, Z3 fallback and countermodel
validation contract. Keep wall time out of search. The allowance bounds charged work.
It makes no promise about elapsed time on a particular machine.

## Allowances

Full requests receive 6,000,000 units. Reduced requests receive 200,000.
The target for an expensive native attempt is about two seconds. Elapsed
time depends on the operation mix and the machine. Fallback can take additional
time. Keep the allowance independent of the clock to preserve reproducibility.

Calibrate on both successful and exhausted queries. Include the list-sort
cost rejection with a string field and the variable-bit split in the focused
sample. Both exhaust a full request. A smaller allowance can shift proofs to
Z3. Compare definitive results before and after fallback, and check the
queries that neither solver decides.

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

The [work.spend capability](../work.strat) charges a named operation before it
runs. The operation name only identifies the charge in a report. At the
request boundary, the ordinary solver provides [Budget](native/budget.strat).
It holds one remaining count and deducts work in constant time. A measured
request provides a profile that delegates to the same deduction and records
the result. Shared congruence traversals use the same capability. Outside
native search, proof simplification provides unlimited work.

If the charge exceeds the remaining count, fail before doing the work.
Otherwise subtract the charge. An exact fit succeeds. A completed proof needs
no extra unit to return. A zero charge is valid only for an empty batch.
Every potentially unbounded computation must encounter positive charges on
each cycle or consume a finite, prepaid batch.

`spend_sum` and `spend_product` compute the batch size with checked arithmetic
and delegate to `spend`. Only `Budget.deduct` compares the charge with the remaining
count and deducts it. A batch size that exceeds `UInt64` exceeds every
allowance. Return `Exhausted` before mutation.
Split estimates into smaller charges where the cost depends on intermediate
results. Never wrap, saturate or manufacture a sentinel.

Search policy cannot read the count through the spending interface.
Derive consumed work at the reporting boundary from the initial and remaining
counts. Report a denied charge separately from work actually consumed.

Strat makes internal fields visible throughout the package. Keep production
reads of remaining work in the budget module. The two endpoints of a measured
interval are observations. The scheduler and arithmetic receive no elapsed
time or work delta.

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
`?` before inspecting an optional result. Do not catch global exhaustion to return an earlier proof, an empty collection,
a partial map, a settled event or a candidate model.

A failed global charge discards the entire request's mutable state. No rollback
is needed for that state. Never resume a partially mutated tableau or publish
a partially validated counterexample. Only completed contradictions yield
`Proven`. Only a model that satisfies every original fact and falsifies the
original goal yields `Falsifiable`. Keep [fallback](fallback.strat) responsible
for handling unknown answers.

## Search strategy

### Rotate pursuits

[Search.refine](native.strat) traverses the declared pursuits from a single
cursor. A successful pursuit advances the cursor to its successor. An
unsuccessful traversal leaves the cursor unchanged. A continuously productive
pursuit receives a turn within one cycle of successful refinements. Earlier
phases can produce steps before search reaches refinement.

The first model with products gets one initial scaled bounds examination.
Subsequent models use the ordinary rotation. Moving all scaling into rotation
lost the proof of `multiply_high_unsigned` in the backend. Giving scaling
priority on every model lost the square parity test. The single initial pass
recovered both. It calls the same theory as the rotation.

### Bound speculation inside arithmetic

[Arithmetic](native/arithmetic.strat) counts relaxation rounds. Each round
solves the current relaxation and tries to derive facts, split, or finish.
A solution in the last permitted round succeeds. An examination that needs
another round discards its relaxation and returns `Outcome.Abandoned`.
The global allowance applies throughout each round.

The speculative limit is four rounds for mentioned products and eight for
all products. Four rounds for both lost cube monotonicity and a bound on a
product of indirectly bounded factors. Eight rounds for both lost square
parity. Premise minimization uses mentioned products. A locally abandoned
trial leaves the last established refutation intact. Global exhaustion
propagates through minimization.

A separate limit prevents repeated one-round examinations from dominating
search. After 32 speculative outcomes that produce a witness or abandon the
attempt, search defers further examinations to final arithmetic. Those
outcomes can occur hundreds of times without exceeding a per-call limit.
This occurred on the second postcondition of `Course.include`. With the
limit, the original proof completed without additional proof steps.

Final arithmetic has no local cap. A settled product model needs no further
examination. A completed open examination already supplied its splits to
refinement. A locally abandoned attempt or adoption of a new witness requires
a fresh examination before saturation.

### Observe a request

Set `STRAT_SOLVER_DETAILS` to a file path to collect one tab-separated row
per native request. `STRAT_SOLVER_STATS` retains its existing aggregate format.
In differential mode the selected answer is Z3's. In native-fast mode it is
the final answer after any fallback. The solver supplies observations and
trace events as functions. The ordinary provider ignores both. A profile
constructs observations and only constructs logical events when tracing is
enabled in a test.

The first seven fields are the digest of the ordered query rendering, query
kind, budget class, native outcome, selected outcome, native microseconds and
total microseconds. Remaining fields are sparse `name=count` pairs. Compare
multisets of rows by digest, kind and budget. Worker order can differ. Do not
combine subsystem and pursuit totals. The same work contributes to both.

`work` and `allowance` report consumed and available work. A `denied_` field
names a charge that did not fit. The indices in `visits`, `steps` and `work`
refer to the declared pursuit order. Arithmetic reports calls, abandonments,
rounds and first-round exhaustions by phase. The `minimize` phase includes
only premise removal trials.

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
    STRAT_SOLVER_DETAILS="$database/details.tsv" STRAT_SOLVER_STATS="$database/report.tsv" \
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

Select the simplest structural limits that preserve the required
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
