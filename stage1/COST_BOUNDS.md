# Cost bounds in stage1

This document is stage1's design for proving `cost` clauses. It replaces
the blocked holders of amortized costs, which do not make the accounting
sound. stage0 keeps its design, and SPECIFICATION.md describes stage0,
until stage1 checks the standard library and the root documents. Where
the two disagree, `DIVERGENCES.md` lists the difference.

The interface is the module `prover.cost_bounds`, written as signatures,
contracts, and `todo` bodies.

## Sources

| Paper | What stage1 takes from it |
|---|---|
| Guéneau, Charguéraud, Pottier, *A Fistful of Dollars* (ESOP 2018) | A function's cost is a concrete cost function that callers see only through its domination by the stated bound. A recursive function is checked by the substitution method against a guessed shape. Domination composes under sum and product. |
| Charguéraud, Pottier, *Verifying the Correctness and Amortized Complexity of a Union-Find Implementation in Separation Logic with Time Credits* (JAR 2017) | Potential is credits stored in a value, hidden behind the type's abstract predicate. Every operation keeps `potential + advertised cost ≥ new potential + actual cost`. |
| Mével, Jourdan, Pottier, *Time Credits and Time Receipts in Iris* (ESOP 2019) | Credits are conserved: they are split and joined, never duplicated. |
| Hofmann, Jost (POPL 2003); Hoffmann, Aehlig, Hofmann (TOPLAS 2012); Hoffmann, Das, Weng (POPL 2017) | A call costs its caller exactly what the callee's annotation states, in the same unit as potential. |

## The model

### Domination constants

`cost R O(g)` holds when the function's cost is at most `c * g + d` for
every input, for some constants `c` and `d`. The constants are the
clause's *domination constants*: its factor `c` and its offset `d`. A
caller never learns their values.

A call charges its caller in the currency of those constants:

| Callee bound | Charge |
|---|---|
| `O(g)`, callee outside the caller's recursion cycle | `Factor * max(g, 0) + Offset` of that clause |
| `O(g)`, callee in the caller's recursion cycle | `CycleFactor * (2^17 * g + 2^16)` |
| `<= e` or `== e` | `e` |

A call in the recursion cycle is the substitution method with the shape
`2^17 * g + 2^16` fixed: the call's arguments are smaller, so the
induction hypothesis bounds its cost by the shape. `CycleFactor` is the
cycle's own constant.

### Cost expressions

A *cost expression* is a sum of terms, each a coefficient times a
monomial of domination constants. The coefficient of the empty monomial
is the *exact part*: the function's own steps, exactly bounded callees,
and potential counted in coins.

Monomials of degree two or more arise from callee cost terms inside
bounds. A call to `fn List[Element: Equal].contains(...)` with the bound
`O(self.length() * time(Element.equal))` charges `Factor_contains *
length * time(Element.equal)`. At the call, `time(Element.equal)`
resolves to the `impl`'s own charge, `Factor_equal * g + Offset_equal`,
so the charge holds the products `Factor_contains * Factor_equal` and
`Factor_contains * Offset_equal`.

### Potential

A `cost potential` clause is a cost expression over the type's fields.
In it, `time(f)` is the domination constant of `f`: `Factor_f +
Offset_f`, the credits that pay for one unit of `f`'s growth. A credit
written in `f`'s currency cancels only charges for `f`.

```truss
public opaque type Queue[Element](inbox: List[Element], outbox: List[Element])
  cost potential inbox.length() * (time(List.push) + time(List.pop))
```

A package reads a type's potential exactly when it reads the type's
fields: the type's own package, and every package for a type that is
public and not opaque. Elsewhere the potential is hidden, as the
abstract predicate hides it in Union-Find.

### What a bound covers

| Bound | Covers |
|---|---|
| Plain | The function's actual cost plus any increase in potential that it leaves in the values it mutates, consumes, or returns |
| Amortized | The function's actual cost plus the net change in that potential |

A caller therefore never reads a callee's potential change: the callee's
bound already holds it. A function changes potential only by its own
steps on values whose potential its package reads: constructing a value,
writing a field (directly or through a `mut` call on the field),
writing an element, and dropping a value.

### Plain bounds over amortized callees

An amortized-only callee may spend potential that its caller did not pay
for in this function. A plain bound that counts such a call adds, once
for each parameter lent or transferred to the callee, the potential that
the parameter held on entry. A value made in the function needs nothing
more: the bound of the call or the steps that made it already paid for
its potential.

| Caller reads the parameter's potential | Entry potential counted |
|---|---|
| Yes | The `cost potential` clause, read at entry |
| No, and the type publishes a bound | The published bound, read at entry |
| No, and the type publishes no bound | None: the bound cannot be proven (`BoundError.UnreadablePotential`) |

### The domination check

Let `A` be the sum of the positive coefficients of the monomials of
degree one or more, and `B` the exact part. A clause is proven by two
goals, which `DominationGoal` names:

| Clause | Goals |
|---|---|
| `O(g)`, with budget `b = 2^17 * g + 2^16` | `ConstantChargesFit`: `A <= b`, and `AllChargesFit`: `A + B <= b` |
| `<= e` | `NoConstantCharges`: `A <= 0`, and `ExactChargesFit`: `B <= e` |
| `== e` | `NoConstantCharges`: `A <= 0`, and `ExactChargesEqual`: `B == e` |

An exact bound states the cost with no hidden constant, so it can count
a call only when the callee's bound is exact too.

`A` and `B` are terms free of domination constants, so the constants
never reach the solver.

## Why the goals suffice

Let `K >= 1` bound every domination constant that the cost expression
mentions, and let `d` be the highest degree of its monomials. Each
monomial's value lies between `0` and `K^d`, and a negative coefficient
only lowers the total, so the real cost is at most `B + K^d * A`. If
`A <= b` and `A + B <= b`, then

```text
B + K^d * A = (A + B) + (K^d - 1) * A <= b + (K^d - 1) * b = K^d * b
```

so the cost is `O(g)` with factor `K^d * 2^17` and offset `K^d * 2^16`.
This is Fistful's composition of dominated functions, with one constant
for every callee. For an exact bound, `A <= 0` makes every monomial's
coefficient at most zero, so the real cost is at most `B`, whatever the
constants are.

A credit in coins lowers `B` but never `A`. It pays for the function's
own steps and for exactly bounded callees, never for a call charged by
its `O` bound. That is the arbitrage that blocked holders guarded
against, and the second goal rules it out for every holder and every
type at once.

## What it accepts and rejects

| Program | Result | Reason |
|---|---|---|
| `List.push` doubles its buffer and pays the copy with the buffer's slack, `max(2 * length - capacity, 0)` | Accepted | The copy is an intrinsic, charged exactly, so a credit in coins pays for it |
| A queue with potential `inbox.length() * (time(List.push) + time(List.pop))` moves its inbox to its outbox | Accepted | The credit cancels the charges for `List.push` and `List.pop` |
| `churn`: an amortized `O(1)` loop that raises one purse and spends another | Rejected: `ConstantChargesFit` | Each iteration adds `4` to `A`, and no credit lowers `A` |
| Two functions that move potential between two types in opposite directions | Rejected: `ConstantChargesFit` | The same reason, for each function on its own |
| `Deque` paying `List.split_off`, `List.reverse`, and `List.append` with `8 * (front.length() - back.length())` | Rejected: `ConstantChargesFit` | The calls are charged in `List`'s constants, and the credit is in coins |
| Merge sort with `O(n * log(n))` | Accepted | The recursive calls are charged the fixed shape |
| A plain `O(n)` function that pushes `n` items onto a list it creates | Accepted | The list's potential was paid by the calls that made it |
| A plain bound that pushes onto a parameter of an opaque type from another package with no published bound | Rejected: `UnreadablePotential` | The entry potential cannot be counted |
| A `<= n` or `== n` bound that calls an `O(1)` callee | Rejected: `NoConstantCharges` | An exact bound cannot hold a domination constant |

## Language in stage1

| Rule | stage1 | SPECIFICATION.md (stage0) |
|---|---|---|
| `time(f)` on a named function or method | Allowed in `cost potential` clauses for any `O` bound of `f`, and in bounds when `f`'s bound mentions no parameter | Only for function parameters and trait methods on type parameters |
| `time(f)` on a method that mutates or returns a type with potential | Defined: `f`'s bound covers the potential | Undefined |
| Who reads a type's potential | Packages that read its fields | Every package |
| Published potential bound | New clause `cost potential <= expression`, over the type's public methods | None |
| Plain bound | Covers potential increases | Covers actual cost only |
| Amortized caller of a plain callee | Counts the callee's bound | Counts the bound plus the net potential change |
| Plain caller of an amortized-only callee | Counts the bound plus the entry potential of each lent or transferred parameter | Counts the bound plus the potential spent, offset by potential saved |
| Crediting a potential decrease | Always, in the exact part | Unless a blocked holder |

## The interface: `prover.cost_bounds`

The module is a module of the prover package, not a package of its own:
its coefficients are `logic.Term`, and the prover's other modules are its
only users. Prover core reaches it only through its `internal`
definitions. Everything else is private to the module, so core never
names a domination constant or a monomial.

| File | `internal` | Private |
|---|---|---|
| `cost_expression.truss` | `CostExpression` with `zero`, `of_exact`, `plus`, `minus`, `times`, `from_term`, `coefficients`, `with_coefficients`; `CostTermValue` | `DominationConstant`, `Monomial`, and the rest of the algebra: `coefficient`, `exact`, `constant_monomials`, `is_exact`, `of_monomial`, `of_constant`, `times_monomial`, `sum`, `choose`, `positive_part`, `constant_units`, `least` |
| `bounds.truss` | `Resource` (with `Calls`), `CallTarget`, `BoundKind`, `BoundShape`, `Bound`, `BoundOwner`, `BoundReference`, `is_exact`, `may_hold_potential`, `domination_constant` | `budget`, `charge_for`, the witnesses `2^17` and `2^16` |
| `calls.truss` | `CallSite`, `CalleeBound`, `CallSummary`, `CallCharge` | Charge selection: `has_bound`, `charged_kind`, `is_candidate`, `candidate_charges`, `least_charge`, `charges_parameter_potential`, `charge_call` |
| `ownership.truss` | `PotentialOwners` with `for_program` and `visibility`; `PotentialVisibility` | `owner`, `has_public_fields`, `has_published_bound`, `can_read_fields` |
| `plan.truss` | `BoundPlan`, `plan_bound`, `charge_of` | None |
| `path_cost.truss` | `PathCost` with `zero`, `charge_steps`, `charge_call`, `record_step_potential_change`, `join`, `since`, `repeated` | None |
| `domination.truss` | `ParameterPotential`, `DominationGoal`, `BoundError`, `domination_for` | `Domination`, `Comparison`, `potential_term`, `spendable_entry_potentials`, `total_charge` |

The module uses the compiler's own types:

| Concept | Type |
|---|---|
| A term or a formula | `logic.Term` |
| A function or a type | `names.DefinitionId` |
| A bound's condition | `List[types.BoundCondition]` |
| A package | `path.Package` |
| A call's place in the source | `core.Origin`, inside `CallSite` |

`CallSite` is the module's own identity, the call's index in the plan.
It holds the origin only to quote the call, so the design does not
depend on an origin naming exactly one call.

`CostExpression.from_term` turns a term in which callee cost terms appear
as atoms, such as an evaluated potential clause or a callee's growth,
into a cost expression. It returns `None` when the term is not a
polynomial in those atoms, for example when an atom appears in a
condition. `coefficients` and `with_coefficients` let loop inference
bound each coefficient on its own without naming a monomial.

## Changes to the stage1 prover

### Removed

| Definition | Where |
|---|---|
| `PotentialHolder`, `ProverAbort.BlocksCreditedPotential` | `core/types.truss` |
| `ProofEnvironment.blocked_holders` and every `blocked_holders` parameter | `core/types.truss`, `core/translate.truss` |
| The retry loop of `translate_run` | `core/translate.truss` |
| `Query.credited_holders`, `Query.newly_blocked_holders` | `core/query.truss` |
| `block_saved_potential`, `collect_reached_types`, `count_held_potential`, `count_declared_potential`, `count_whole_potential`, `list_blocked_holders`, `make_potential_credit` | `core/counters.truss` |
| `credit_symbol` and the `cost.credit` and `cost.is_credited` declarations | `core/costs.truss`, `core/counters.truss` |
| `CostCounted` (`NoPotential`, `PotentialChange`, `PotentialGrowth`), `make_counted_charge` | `core/types.truss`, `core/costs.truss` |
| `compute_arguments_potential_change`, `compute_call_potential_change`, the `compute_potential_change` and `compute_held` arguments of `spend_operation_core` | `core/potentials.truss`, `core/amounts.truss`, `core/counters.truss` |
| The `Err(BlocksCreditedPotential(..))` arms | `amounts`, `calls`, `contract_axioms`, `facts`, `lambdas`, `laws`, `potentials` |
| `catalog.Unbounded.UncountedPotential` and its description | `catalog/types.truss`, `catalog/describe.truss` |

`ProverAbort` keeps one variant, so it becomes `UnsupportedError`.

### Changed

| Definition | Change |
|---|---|
| `SpentEntry.amount` | A `CostExpression`. `SymbolicState.spent` becomes a list of `PathCost`, one for each counter. |
| `compute_promised_amount`, `cost_bound`, `cost_units` | Become `charge_for` and `budget`. `reduce_cost_constants` stays: a factor absorbs a constant multiple. |
| `compute_callee_amount` | Charges through `charge_call`. Several bounds of one kind are combined by `CostExpression.least`, never by `logic.smaller`. |
| `compute_fallback_metric_charge`, `make_method_cost`, `find_method_cost_bound` | A trait method cost term resolves to the `impl`'s charge, a cost expression in the `impl`'s constants. `Symbol.MethodCost` stays only for a bound that the `impl` does not state. |
| `compute_function_value_amount` | A function value's bound charges the constants of `BoundOwner.FunctionValue`. |
| `spend_copy` | Charges `Copyable.copy`'s bound, which covers the potential of the copy. |
| `spend_contract_call`, `spend_indirect_call`, `spend_intrinsic` | Charge the call alone. An intrinsic's cost is exact. |
| `spend_declared_potential`, `spend_enclosing_change`, `spend_forgotten`, `assume_element_potential_change`, `spend_provided` | Call `PathCost.record_step_potential_change` for potential that the package reads, under every counter that may hold potential. |
| `compute_potential`, `state_potential_type` | Return a cost expression. `Symbol.Potential` splits into an exact part and one function for each monomial that the clause mentions. A clause is evaluated with `time(f)` as `domination_constant`. A type whose potential the package cannot read has a nonnegative potential and nothing more. |
| `join_spent`, `cost_since`, `spend_quantifier` | Become `PathCost.join`, `PathCost.since`, and `PathCost.repeated`. |
| `enter_loop_costs`, `measure_gained` | A plain counter keeps only `PotentialGain.NoGain`. An amortized counter keeps its gains, measured as cost expressions. A loop clause is checked by `domination_for` on `PathCost.since`. |
| `find_cost_bound`, `list_unbounded_parts` | Bound each coefficient of a cost expression on its own. |
| `check_cost_promise`, `check_lambda_exits` | Prove the goals of `domination_for`. A failed `ConstantChargesFit` gets its own description. |
| `check_expected_promise` | Unchanged: it reads the function's own bound, not its charges. |

### Added

- A pass that builds the `CallSummary` of each call before symbolic
  execution: its bounds, whether the callee is in the recursion cycle
  (`list_recursion_group`), and the parameters lent or transferred to
  it.
- The description of each `DominationGoal` and `BoundError` in the
  catalog. A failed `ConstantChargesFit` explains that a credit in coins
  cannot pay for a call charged by its `O` bound, and names the call and
  the `time(f)` that the potential could be written in.

## Changes to the stage1 type checker

| Change | Where |
|---|---|
| Resolve `time(f)`, `allocations(f)`, and `allocated_bytes(f)` for a named function or method, besides parameters and trait methods | `resolve/walk.truss`, `infer` (`SpecificationCall.MethodCost` becomes a callee cost term with any target), `core.ExpressionKind.MethodCost`, MIR lowering |
| Allow them in `cost potential` clauses for any `O` bound, and in bounds only when the callee's bound mentions no parameter | `interface/check.truss` |
| Parse and check `cost potential <= expression` over public members | the parser, `interface` (a published bound beside `declares_potential`) |
| Drop the rule that `time(...)` is undefined for a method that mutates or returns a type with potential | the cost term checks in `infer` and `interface` |

## The standard library and the documents

stage0 checks the library and the root documents in CI, so neither
changes until stage1 does that work:

- `Deque`, `Map`, and `ByteQueue` keep potentials in coins that pay for
  calls charged by `O` bounds. stage1 rejects them. Their rewrite, in
  their callees' currency, waits until stage1 proves the library.
- SPECIFICATION.md and GUIDE.md keep stage0's rules. This document is the
  reference for stage1 until then.
- `DIVERGENCES.md` records each claim of stage0's cost fixtures that
  stage1 does not meet. AGENTS.md records that this design is stage1's
  alone, so that no change ports blocking back.

## Tests

`prover/cost_bounds/cost_bounds.tests.truss` tests the module, and runs
with `truss test -C stage1/toolchain/prover`:

- `charge_for` charges a callee outside the cycle in its own constants,
  and one in the cycle by the shape.
- `times_monomial` and `plus` keep the coefficient of every monomial.
- `constant_units` ignores negative coefficients.
- `goals` of an `O` bound are `ConstantChargesFit` and `AllChargesFit`,
  those of a `<=` bound are `NoConstantCharges` and `ExactChargesFit`,
  and those of an `==` bound are `NoConstantCharges` and
  `ExactChargesEqual`.
- `domination_for` reports `UnreadablePotential` for a spendable
  parameter with no entry potential.

`probes/prover.tests.truss` holds the whole programs of the table in
"What it accepts and rejects". They are type-checked and proven, but not
run on the development machine.

## Order of work

1. Write the bodies of `prover.cost_bounds` and its tests.
2. Make `SpentEntry` hold cost expressions, and route charges through
   `charge_call` and own-step potential through
   `record_step_potential_change`.
3. Remove blocking: the abort, the retry loop, the environment and query
   fields, and the propagation arms.
4. Move loops, lambdas, and quantifiers onto `PathCost`.
5. Split `Symbol.Potential`, and evaluate `time(f)` in potential clauses.
6. Resolve and check `time(f)` on named functions, and the published
   potential bound, in the type checker.
7. Add the catalog descriptions and the probes.
8. Record the divergences in `DIVERGENCES.md` and the scope in AGENTS.md.

## Decisions

| Question | Decision |
|---|---|
| The syntax of the published potential bound | `cost potential <= expression`, over the type's public methods, beside the type's `cost potential` clause |
| Whether `time(f)` in a potential may name a callee whose bound grows with several arguments | Yes, for any `O` bound. Credits of `m * time(f)` pay for a call whose growth is at most `m`. Where they fall short, the rest of the charge stays a positive coefficient, and `ConstantChargesFit` decides. The check needs no rule of its own. |
| Whether an exact bound, `<=` or `==`, counts potential | Yes, as any plain bound does: it covers the potential increase, in the exact part. Potential written in a callee's constants makes an exact bound unprovable, through `NoConstantCharges`, as it should: an exact bound cannot depend on a hidden constant. |
