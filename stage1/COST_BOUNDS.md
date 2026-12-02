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
| Charguéraud, Pottier, *Verifying the Correctness and Amortized Complexity of a Union-Find Implementation in Separation Logic with Time Credits* (JAR 2017) | Potential is credits stored in a value, hidden behind the type's abstract predicate. Every operation keeps `potential + advertised cost ≥ new potential + actual cost`. A worst-case bound cannot draw on saved credits (§8). |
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

A potential is never negative: a negative potential would let a
function create credits from nothing (Fistful, §4.4). Its value
depends on domination constants that no one learns, so the prover
proves each coefficient nonnegative for every valid value of the type
(`PotentialGoal.CoefficientIsNonnegative`), not only their sum. A
published bound `cost potential <= e` must hold for every value of the
constants too, so the prover proves each coefficient of `e` minus the
potential nonnegative (`PotentialGoal.PublishedBoundCovers`).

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

### Capabilities

A capability that a function uses is an implicit parameter, and its
provider is a value like any other: it holds its potential as
Union-Find's abstract predicate holds its credits. A call of a
capability method lends the provider, and the method's bound means what
any bound means, checked in the `impl` with the provider as `self`. An
`impl` that spends credits it saved needs an amortized bound in the
capability, as Union-Find's `find` advertises an amortized cost.

The provider's potential is paid when the provider is constructed, so
a `provide` block charges nothing. A plain caller of an amortized-only
capability method counts the provider's entry potential, as for any
lent parameter (`Parameter.Provider`). A function that is generic over
the capability cannot read that potential, so it states an amortized
bound instead.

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
The argument counts potential as credits, so it needs each potential
to be nonnegative for every value of the constants, which the
potential goals prove.
This is Fistful's composition of dominated functions, with one constant
for every callee. For an exact bound, `A <= 0` makes every monomial's
coefficient at most zero, so the real cost is at most `B`, whatever the
constants are.

In a recursion cycle, let `K` and `d` cover every monomial but
`CycleFactor`, and let `C = max(1, K^d)`. A call in the cycle is charged
`CycleFactor` times the shape at its smaller arguments, and the
induction hypothesis bounds its cost by `C` times that shape. Valuing
`CycleFactor` as `C`, every monomial's value is at most `C`, so the same
calculation bounds the cost by `C * b`, which is the hypothesis at the
caller's arguments. The induction closes on two conditions:

- `CycleFactor` appears only in monomials of degree one. `charge_for`
  requires the bound of a callee in the cycle to be exact, and
  `CallSummary`'s invariant states it.
- No monomial names a constant of a member of the cycle. That
  member's factor is `C * 2^17`, so `K` would have to be at least
  `K^d * 2^17`. The prover rejects such a monomial.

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
| A plain bound that calls an amortized-only method of a capability that the function uses | Rejected: `UnreadablePotential` | The provider is an implicit parameter whose potential the function cannot read |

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
| Crediting a potential decrease | An amortized bound credits it in every coefficient; a plain bound never does | Unless a blocked holder |
| A repeated `cost potential` clause | Rejected with `RepeatedClause` | The second clause is ignored |
| A capability method's bound | Means what any bound means, checked with the provider as `self` | Covers the change in the provider's potential, whether plain or amortized |
| `provide` | Charges nothing: the provider's potential was paid when it was constructed | The enclosing plain bound pays the provider's initial potential |
| A `for` loop over a cursor | `next` is called as any callee, and its contract is not read for costs | `next`'s cost clauses are read, and a loop whose `next` has none that it can read is rejected as `UnreadableCursor` |

## The interface: `prover.cost_bounds`

The module is a module of the prover package, not a package of its own:
its coefficients are `logic.Term`, and the prover's other modules are its
only users. Prover core reaches it only through its `internal`
definitions. Everything else is private to the module, so core never
names a domination constant or a monomial.

| File | `internal` | Private |
|---|---|---|
| `cost_expression.truss` | `CostExpression` with `zero`, `of_exact`, `plus`, `minus`, `times`, `from_term`, `coefficient_count`, `coefficients`, `with_coefficients`; `CostTermValue` | `DominationConstant`, `Monomial`, and the rest of the algebra: `coefficient`, `exact`, `constant_monomials`, `is_exact`, `of_monomial`, `of_constant`, `times_monomial`, `sum`, `choose`, `positive_part`, `constant_units`, `least` |
| `bounds.truss` | `Resource` (with `Calls`), `CallTarget`, `BoundKind`, `BoundShape`, `Bound`, `BoundOwner`, `BoundReference`, `is_exact`, `may_hold_potential`, `domination_constant` | `budget`, `charge_for`, `CallTarget.covers`, the witnesses `2^17` and `2^16` |
| `calls.truss` | `CallSite`, `CalleeBound`, `Parameter`, `CallReach`, `TargetReach`, `CallSummary`, `CallCharge` | Charge selection: `counts`, `has_bound`, `charged_kind`, `is_candidate`, `candidate_charges`, `least_charge`, `find_reach`, `charge_receiving_targets`, `select_charge`, `charges_parameter_potential`, `charge_call` |
| `ownership.truss` | `PotentialOwners` with `for_program` and `visibility`; `PotentialVisibility` | `owner`, `has_public_fields`, `has_published_bound`, `can_read_fields` |
| `plan.truss` | `BoundPlan`, `plan_bound`, `charge_of` | None |
| `path_cost.truss` | `PathCost` with `zero`, `charge_steps`, `charge_call`, `record_step_potential_change`, `join`, `since`, `repeated` | None |
| `domination.truss` | `ParameterPotential`, `DominationGoal`, `BoundError`, `domination_for` | `Domination`, `Comparison`, `potential_term`, `spendable_entry_potentials`, `total_charge` |
| `potential.truss` | `PotentialGoal`, `nonnegative_potential_goals`, `published_bound_goals` | None |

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

A `calls` bound names its target in the terms of the function that
states it: a parameter of that function, a capability, or a method of a
capability. For each target that the caller counts, a call states its
*reach*, a `CallReach`:

| Reach | Meaning | Charge |
|---|---|---|
| `Tracked(is_call_of_target, receiving_targets)` | Whether the call is itself a call of the target, and which of the callee's own targets receive it, such as the callee's parameter that the caller's function argument is passed to | One for a call of the target, plus, for each receiving target, the least of the callee's bounds that cover it |
| `Untracked` | The call may reach the target in a way that no bound states, such as through a lambda that captures it | None: the call is unbounded |

A bound on a capability covers each method of the capability, and
every other target covers only itself. A call with no receiving
target and no call of the target is charged zero. Bounds of one
receiving target are alternatives, so the least is charged; the bounds
of different receiving targets add up.

Coefficients are compared as terms, with `identical`. Monomials are
compared by value, with `==`, which `BoundOwner` and `BoundReference`
derive: two equal monomials need not be identical values. The algebra's
contracts state the exact part and the coefficient of each monomial
that the result lists, and a result lists the monomials that its
operands list.

`CostExpression.from_term` turns a term in which callee cost terms appear
as atoms, such as an evaluated potential clause or a callee's growth,
into a cost expression. It returns `None` when the term is not a
polynomial in those atoms, for example when an atom appears in a
condition. `coefficients` and `with_coefficients` let loop inference
bound each coefficient on its own without naming a monomial.

## Changes to the stage1 prover

The old accounting is removed. Each place where the module plugs in is a
`todo` hole, and the prover type-checks with the holes.

### Removed

| Definition | Where |
|---|---|
| `PotentialHolder`; `ProverAbort`, whose one remaining variant became `UnsupportedError`; `ProofEnvironment.blocked_holders`; `CostCounted`; `CostCharge` | `core/types.truss` |
| The retry loop of `translate_run`, `translate_run_once`, every `blocked_holders` parameter, `is_capability_implementation` | `core/translate.truss` |
| `Query.credited_holders`, `Query.newly_blocked_holders`, `Query.holds_elements_potential`, `CallAmount.counts_potential` | `core/query.truss` |
| `make_potential_credit` with `cost.credit`, `cost.is_credited`, and `cost.saved`; `list_blocked_holders`, `count_held_potential`, `count_declared_potential`, `count_whole_potential`, `collect_reached_types`, `block_saved_potential`; the matrix of `spend_operation_core`, which became `spend_charges` | `core/counters.truss` |
| `make_counted_charge`, `cost_bound`, `cost_units`, `cost_since`, `credit_symbol`; `join_spent` and its alignment of shared potential | `core/costs.truss` |
| `compute_promised_amount`; the potential exclusion in `find_method_cost_bound`, which made `time(...)` undefined for a method that mutates or returns a type with potential; `counts_provider_potential`, which treated a capability implementation's plain bound as amortized; the potential parameters of `spend_contract_call`, `spend_indirect_call`, and `spend_intrinsic` | `core/amounts.truss`, `core/cost_promises.truss` |
| `compute_arguments_potential_change`, `compute_call_potential_change`, `assume_element_potential_change`, `spend_declared_potential`, `spend_enclosing_change`, `spend_forgotten`, `spend_provided`, and the potential of a collection's elements | `core/potentials.truss` |
| `PotentialGain`, its rules, and `measure_gained` | `core/loop_costs.truss` |
| The cursor loop's read of `next`'s contract, and `UnreadableCursor` | `core/reader.truss` |
| The declared types of arguments and results, which were carried only to compute their potential at a call | `core/types.truss`, `core/kernel.truss`, `core/calls.truss` |
| `Unbounded.UncountedPotential`, `Construct.UnreadableCursor` | `catalog` |
| Each `Result` that only forwarded the blocking abort. `find_static_bound`, `find_readable_clause`, and the law facts return an `Option`, a `List`, or `Unit`. | `core` |

### Holes

| Function | File | Filled by |
|---|---|---|
| `compute_matching_cost_charge` | `core/amounts.truss` | `BoundPlan.charge_of` and `PathCost.charge_call` |
| `check_cost_promise` | `core/cost_promises.truss` | the goals of `domination_for` |
| `check_lambda_exits` | `core/counters.truss` | the goals of `domination_for` |
| `spend_quantifier` | `core/counters.truss` | `PathCost.since` and `PathCost.repeated` |
| `describe_fork_state` | `core/forks.truss` | `PathCost.since` |
| `merge_paths` | `core/kernel.truss` | `PathCost.join`, with each coefficient named by a fresh symbol, as the old join named the merged amount, so that terms do not grow with each join |
| `forget_changes` | `core/kernel.truss` | `record_step_potential_change` for each dropped value |
| `make_clause_bound` | `core/loop_costs.truss` | the plan's budget |
| `check_loop_iterations` | `core/loop_costs.truss` | `domination_for` on `PathCost.since` of an iteration |
| `leave_loop_costs`, three holes | `core/loop_costs.truss` | the plan's budget and `PathCost.since` |
| `write_through_place` | `core/reader.truss` | `record_step_potential_change` for a field or element write |
| `apply_construct` | `core/values.truss` | `record_step_potential_change` for the constructed value |

`read_provide` has no hole: a `provide` block charges nothing.

A loop needs no measure of gained potential. An iteration's `PathCost`
holds its potential change, so `domination_for` counts an amortized
clause's net change in each iteration, and the sum over iterations
telescopes.

### Changed

| Definition | Change |
|---|---|
| `SpentEntry.amount` | A `PathCost`, one for each counter. |
| `compute_callee_amount` | Charges through `charge_call`. Several bounds of one kind are combined by `CostExpression.least`, never by `logic.smaller`. |
| `compute_fallback_metric_charge`, `make_method_cost`, `find_method_cost_bound` | A trait method's callee cost term resolves to the `impl`'s charge, a cost expression in the `impl`'s constants. `Symbol.MethodCost` stays only for a bound that the `impl` does not state. |
| The reader of `mir.Specification.CalleeCost` | In a potential clause, a callee cost term evaluates to `domination_constant` of the callee's clause, through `CostExpression.from_term`. In a function's own bound, it is an atom, as the Decisions describe. A named callee reaches `MetricOfNonTraitMethod` until then. |
| `compute_function_value_amount` | A function value's bound charges the constants of `BoundOwner.FunctionValue`. |
| `spend_copy` | Charges `Copyable.copy`'s bound, which covers the potential of the copy. |
| `compute_potential`, `state_potential_type` | Return a cost expression. `Symbol.Potential` splits into an exact part and one function for each monomial that the clause mentions. A type whose potential the package cannot read has a nonnegative potential and nothing more. |
| `find_body_cost` | Stops adding the result's potential to an inferred cost. Construction records it as a step potential change, so adding it again would count it twice. |
| `find_cost_bound`, `list_unbounded_parts` | Bound each coefficient of a cost expression on its own, through `coefficients` and `with_coefficients`. |
| `check_expected_promise` | Unchanged: it reads the function's own bound, not its charges. |
| `translate_type` | Obliges `nonnegative_potential_goals` of the potential in place of `0 <= potential`, and `published_bound_goals` when the type publishes a bound. |

### Added

- A pass that builds the `CallSummary` of each call before symbolic
  execution: its bounds, whether the callee is in the recursion cycle
  (`list_recursion_group`), the parameters lent or transferred to it,
  and its reach for each target that a `calls` bound counts. The
  summary lists only the callee bounds whose `when` condition holds in
  the run being checked. A callee's growth is written over the callee's
  parameters, so at the call, core substitutes the call's arguments in
  each coefficient of the charge, through `coefficients` and
  `with_coefficients`.
- A rejection of a callee cost term that names a member of the
  recursion cycle being checked, the function itself included.
- The description of each `DominationGoal` and `BoundError` in the
  catalog. A failed `ConstantChargesFit` explains that a credit in coins
  cannot pay for a call charged by its `O` bound, and names the call and
  the `time(f)` that the potential could be written in.

## Changes to the stage1 type checker

| Change | Where |
|---|---|
| A callee cost term names any callee: a function parameter, a named function, a method of a type, or a trait method of a type or of a type parameter. `SpecificationCall.MethodCost`, `core.ExpressionKind.MethodCost`, and `mir.Specification.MethodCost` became `CalleeCost`. The MIR callee is a `core.Target`. | `infer`, `core`, `mir` |
| `TypesCode.UndefinedCalleeCost` rejects a callee cost term in a cost bound whose callee's bound mentions a parameter, and one in a potential whose callee has no `O` bound on that resource. `ElaboratedDefinition.metric_bounds` lists each function's unconditional bounds; it is part of the definition's contract, not of its type, so it is not in `Signature`. | `infer/clauses.truss`, the elaborator |
| `cost potential <= expression` is the type clause `TypeClauseKind.PotentialBound`. `ParserCode.PotentialBoundWithoutPotential` rejects it on a type with no potential. `TypesCode.FieldInPotentialBound` rejects a field read in it, and `PrivateInPublic` rejects a name that other packages cannot see. `TypeInterface.publishes_potential_bound` records it, and MIR lowers it beside the potential. | the parser, `infer/exported_parts.truss`, `interface`, `mir` |
| A repeated `cost potential` clause, or a repeated published bound, is rejected with `RepeatedClause`. | the parser |

The placement checks are in inference, not in `interface`, because only
inference identifies the callee. A named callee's term carries no type
arguments, since domination constants belong to a definition's clause.
How to charge a generic callee whose bound names its own type
parameters' cost terms is open.

## The standard library and the documents

stage0 checks the library and the root documents in CI, so neither
changes until stage1 does that work:

- `Deque`, `Map`, and `ByteQueue` keep potentials in coins that pay for
  calls charged by `O` bounds. stage1 rejects them. Their rewrite, in
  their callees' currency, waits until stage1 proves the library.
- SPECIFICATION.md, GUIDE.md, and DIAGNOSTICS.md keep stage0's rules and
  codes. This document is the reference for stage1 until then.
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
- A credit in a callee's constants cancels the charge for that callee,
  and a credit in coins leaves the constant units unchanged.
- An amortized bound counts a decrease in potential, and a plain bound
  does not.
- A plain caller is charged the callee's plain bound when the callee
  also states an amortized one.
- A plain bound cannot spend the potential of a provider that it
  cannot read.
- A callee's `calls` bound counts only the target it names; the bounds
  of two receiving parameters add up; an unreached call is charged zero;
  a bound on a capability covers its methods; an untracked call is
  unbounded.
- Every coefficient of a potential is obliged to be nonnegative, and a
  published bound is obliged to cover each coefficient of the
  potential.

`probes/prover.tests.truss` holds the whole programs of the table in
"What it accepts and rejects". They are type-checked and proven, but not
run on the development machine.

## Order of work

The module, the removal of the old accounting, and the type checker's
changes are done. What remains:

1. Make `SpentEntry` hold a `PathCost`, add the pass that builds each
   `CallSummary`, and fill the holes.
2. Make the changes in the prover's Changed table.
3. Split `Symbol.Potential`, and evaluate callee cost terms in potential
   clauses.
4. Add the rejection of a callee cost term that names a member of the
   recursion cycle, the catalog descriptions, and the probes.
5. Record the divergences of stage0's cost tests in `DIVERGENCES.md`,
   and the scope in AGENTS.md.

## Decisions

| Question | Decision |
|---|---|
| The syntax of the published potential bound | `cost potential <= expression`, over the type's public methods, beside the type's `cost potential` clause |
| Whether `time(f)` in a potential may name a callee whose bound grows with several arguments | Yes, for any `O` bound. Credits of `m * time(f)` pay for a call whose growth is at most `m`. Where they fall short, the rest of the charge stays a positive coefficient, and `ConstantChargesFit` decides. The check needs no rule of its own. |
| Whether an exact bound, `<=` or `==`, counts potential | Yes, as any plain bound does: it covers the potential increase, in the exact part. Potential written in a callee's constants makes an exact bound unprovable, through `NoConstantCharges`, as it should: an exact bound cannot depend on a hidden constant. |
| What `time(g)` in a function's own bound means | An atom that stands for `g`'s charge, which is constant because `g`'s bound mentions no parameter. The function's check charges each call to `g` the atom, in the kind of `g`'s bound, so the budget stays exact and `plan_bound` applies. A caller replaces the atom with `g`'s charge through `from_term`: Fistful's composition of dominated functions. |
| A callee cost term that names a member of the recursion cycle being checked | Rejected by the prover. That member's constants are determined by the check that would use them, so the induction in "Why the goals suffice" cannot close. |
| How a capability's provider holds potential | As any value does, in Union-Find's way: a capability method's bound means what any bound means, `provide` charges nothing, and a plain caller of an amortized-only capability method counts the provider's entry potential. The rules of SPECIFICATION.md that a plain `impl` bound covers the provider's potential and that `provide` pays it are dropped: they let a plain bound hold for a call that spends saved credits, so the bound was not a bound on the actual cost. |
