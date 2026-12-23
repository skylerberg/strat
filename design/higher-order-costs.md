# Higher-order resource contracts

This proposal extends the information a library can export about callback
invocations. The integration tests linked below use the current language.
The declarations in text blocks illustrate proposed syntax.

## The missing guarantee

Consider a traversal that passes itself to a library function.

```text
fn visit_children(size: UInt64, visit: (fn(child: UInt64) requires child < size))
  requires size >= 2
  cost calls(visit) == 2
  cost time O(time(visit))
```

Two implementations satisfy this signature.

| Arguments to the two calls | Sum of child sizes | Recurrence with constant local work |
|---|---|---|
| 1 and n − 2 | n − 1 | T(n) = T(1) + T(n − 2) + O(1) |
| n − 1 and n − 1 | 2n − 2 | T(n) = 2T(n − 1) + O(1) |

Both terminate. The first makes linearly many calls. The second makes
exponentially many. A client that sees only the signature must allow either
implementation. The [first traversal](../integration-tests/prover/cost/prover.cost-recursive_calls_need_an_aggregate_resource_measure.strat)
therefore fails to prove linear time. The [second traversal](../integration-tests/prover/cost/prover.cost-recursive_callback_doubles_work.strat)
must continue to fail even after the library can export more information.

The prover already instantiates a recursive function's cost on an arbitrary
transition permitted by the callback contract. Multiplying this cost by the
call count loses the relationship between siblings. A stronger contract
must express that relationship and survive separate compilation.

## Two independent guarantees

I propose extending `calls` with an optional weight and making the local
part of a cost bound explicit when a function delegates work.

```text
fn visit_children(size: UInt64, visit: (fn(child: UInt64) requires child < size))
  requires size >= 2
  cost calls(visit) == 2
  cost calls(visit, weight: fn(call) { call.entry.child }) <= size - 1
  cost time O(1) + total_time(visit)
```

The weighted clause bounds the sum of a nonnegative integer expression over
actual invocations. The unweighted clause uses weight one. A call that
receives an empty input still costs one invocation. The weight can be zero.
The checker must prove nonnegativity wherever the weight is used.

The final clause bounds local work by a constant and adds the inclusive
time of each direct invocation of the parameter exactly once. The coefficient
of the aggregate is one. Writing `O(1 + total_time(visit))` would allow an
unknown multiplier on recursive work. Even a factor of two on a single
recursive call can invalidate a linear recurrence.

For a callback with cost at most a·w + b, a weight bound W and a count
bound K imply delegated cost at most a·W + b·K. A nonrecursive caller can
hide fixed coefficients in O. A recursive caller must use the same
induction hypothesis at every call in the cycle. For the example above,
T(n) ≤ A·n + B follows from local cost d and

```text
d + A·(n − 1) + 2B ≤ A·n + B
```

Choose B to cover the base cases and A ≥ d + B. This also explains why
a parent that scans its entire subtree on every descent needs a different
bound. A proof of disjoint siblings alone gives no bound on that scan.

## What the checker needs to know

A weight lambda binds a logical view of one invocation. The fields
`entry` and `exit` expose parameter values in the same states as `old`
and ordinary parameter references in a postcondition. The field `result`
exposes the return value. The names come from the declared callback type.
An owned input remains available in the entry state. A mutable input has
both states. The checker can lower the lambda against the existing call
transition. No list of events or runtime record is required.

For example, a parser can export a bound on delegated token weight.

```text
cost calls(parse_item) <= old(cursor.remaining()) - cursor.remaining() + 1
cost calls(parse_item, weight: fn(call) {
  call.entry.inner.size() - call.exit.inner.size()
}) <= old(cursor.size()) - cursor.size()
```

The callback must preserve the unconsumed prefix of the reversed token
sequence. This proves that each difference is nonnegative. The loop adds
each difference to the sum. Separators and recovery can consume tokens
outside the callback, so the sum can be strictly smaller than the total
decrease. A failing attempt that consumes nothing contributes one call and
zero token weight. The [cursor example](../integration-tests/prover/cost/cursor_progress_is_a_callback_resource_measure.strat)
checks this case for ordinary time bounds.

For recursion, local work also needs a budget. If the loop performs
constant work per separator, the caller needs a joint inequality such as
W + K − 1 ≤ input consumed. Separate upper bounds W ≤ n and K ≤ n + 1
lose this fact. A weight of `1 + consumed` proves the joint bound with
one sum. The first operand can still require a separate argument about
delegation before consumption. A nesting limit alone gives no such credit.

The [erased counter example](../integration-tests/prover/cost/sibling_calls_accumulate_an_erased_resource_measure.strat)
proves the sum for an arbitrary split using a mutable proof parameter.
[Duplicating the larger child](../integration-tests/prover/cost/prover.ensures-repeated_siblings_exceed_the_resource_measure.strat)
violates the aggregate bound with the same call count. These experiments
establish the arithmetic. A user-supplied counter cannot
by itself certify resource use. The verifier must charge every invocation,
including calls through aliases and forwarded parameters.

## What authors should write

Ordinary calls to `items.map(transform)` should keep their signatures at
the call site. The [map experiment](../integration-tests/prover/cost/map_sums_a_callback_resource_measure.strat)
passes a proof function explicitly. It proves a bound in the number of
strings plus the sum of their byte lengths for a character-counting
callback. This works today, but requiring every caller to supply the
measure duplicates the callback contract.

For reusable combinators, allow a weight law quantified over pure
nonnegative measures. For map the law is

```text
for every w, the sum of w(call.entry.element) over calls to transform
equals items.model().sum(w)
```

The library proves this once, using the same arbitrary measure as the
experiment. The caller instantiates w with a bound from the supplied
callback. A constant measure recovers ordinary call counts. A callback
without a useful dependent contract can still use `time(transform)`.

Start with explicit weights. Add inference of measure arguments once the
checker can verify the explicit form. When inference fails, report the
required inequality and the available callback contract. A public bound
must remain checkable from imported signatures alone.

## Design checks

| Program | Reusable guarantee | Evidence and limits |
|---|---|---|
| Map | Sum over element occurrences, including equal values | [Generic map](../integration-tests/prover/cost/map_sums_a_callback_resource_measure.strat) and [understated measure](../integration-tests/prover/cost/prover.cost-callback_exceeds_its_resource_measure.strat) |
| Flatten | Number of rows plus total row length | [An amortized emitter appends each row](../integration-tests/prover/cost/flatten_sums_an_amortized_callback_resource_measure.strat). Empty rows still cost an iteration. |
| Fold | Initial credit plus item weights minus final credit | [The accumulator changes between steps](../integration-tests/prover/cost/fold_transfers_a_resource_measure_between_steps.strat). Intermediate credits cancel. |
| Sort | Sum over compared pairs with multiplicity | [A three-element sorting network](../integration-tests/prover/cost/sort_charges_a_pairwise_resource_measure.strat) checks costs after swaps. General sort needs a bound on repeated comparisons. A permutation proof cannot supply one. |
| Tree traversal | One unit per node plus the sum of leaf weights | [The direct recursion control](../integration-tests/prover/cost/tree_sums_a_leaf_callback_resource_measure.strat) passes a callback down both branches. |
| Graph traversal | Each distinct visited vertex contributes its outdegree once | [The traversal](../integration-tests/prover/cost/edges_use_an_injective_resource_measure.strat) uses `probability.injective_sum_bound`. Its caller must prove the visit order is injective. |
| Mutable parser | Successful steps strictly decrease a measure. Failure may leave it unchanged. | [Early exit](../integration-tests/prover/cost/cursor_progress_is_a_callback_resource_measure.strat) |
| Nested parser | Preserve enclosing input and transfer child potential once | [Group entry](../integration-tests/prover/cost/nested_group_transfers_amortized_cursor_potential.strat) and [recursive siblings](../integration-tests/prover/cost/recursive_siblings_delegate_through_a_callback.strat) exercise separate obligations. The complete parser proof remains open. |
| Queue | Transfer potential across successive mutations | [Deque drain](../integration-tests/prover/cost/queue_callbacks_share_an_amortized_resource_measure.strat) uses the standard library's amortized pop. |
| Repeated recursion | Reject two large children charged to the same parent | [Repeated work](../integration-tests/prover/cost/prover.cost-recursive_callback_doubles_work.strat) and [double spending](../integration-tests/prover/cost/prover.cost-recursive_siblings_cannot_spend_the_same_cursor_potential.strat) |

## Implementation order

1. Lower weighted counts alongside the existing invocation counts. Use
   the same ledger for functions and loops. Evaluate the weight on each
   callback transition, including an error result. Check early returns,
   loop exits, zero invocations and forwarding. Reject an unsupported
   escape if it prevents the checker from bounding the aggregate.
2. Separate local work from delegated work in summaries. Keep a distinct
   coefficient for each callback parameter. Compose forwarding by
   substitution. If two parameters receive the same function, count both
   sets of invocations. Charge nested work once through its immediate
   caller. Keep the current uniform bound available for old signatures.
3. Instantiate recursive costs from the weighted laws. Compare actual
   induction terms including their additive constants. Require the
   unequal split to pass with the stronger signature. Keep the original
   weak signature as a negative control. Check a split with the same
   call count and duplicated input against the stronger signature too.
4. Generalize measure inference over collections. Check exact allocations
   separately from asymptotic time. The [allocation example](../integration-tests/prover/cost/allocations_sum_an_exact_callback_resource_measure.strat)
   proves equality including an empty iteration. Apply the same additive
   semantics to allocated bytes. Peak live memory and parallel span need
   different composition rules.
5. Apply the contracts to the parser. Check that sibling intervals,
   local scans, failed attempts and returned potential each have a
   single charge. Then prove the size and validation bounds for the AST
   before composing the public source-length bound.

## Related work

[Hoffmann and colleagues](https://www.cs.cmu.edu/~janh/assets/pdf/HoffmannW15.tr.pdf)
analyze higher-order functions with resource-annotated types and isolate
the cost of map when its function argument is unknown. This motivates a
separate local bound.

[Danner and colleagues](https://arxiv.org/abs/1506.01949) extract
higher-order cost and size recurrences. This motivates keeping the
callback's dependence on the input through instantiation.

[Guéneau, Charguéraud and Pottier](https://armael.deuxfleurs.page/publis/gueneau-chargueraud-pottier-coq-bigO.pdf)
combine time credits and asymptotic reasoning. This motivates tracking
credit transfers through mutation and preserving exact coefficients at
recursive boundaries.
