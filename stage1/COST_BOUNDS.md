# Cost bounds

This document is the design for proving `cost` clauses. It replaces the
blocked holders of amortized costs, which do not make the accounting
sound. stage1 implements it in the module `prover.cost_bounds` and in
the prover's core, and stage0 in the library `stage0/prover/cost_bounds`
and in its prover's core. SPECIFICATION.md states the rules for users.
[COST_OBLIGATIONS.md](COST_OBLIGATIONS.md) designs the next form, in which
`cost_bounds` maps a function's MIR to a plan of ghost counters and
obligations, and the core holds no cost semantics.

## Sources

| Paper | What the design takes from it |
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

## Language changes

| Rule | Before | Now |
|---|---|---|
| `time(f)` on a named function or method | Only for function parameters and trait methods on type parameters | Allowed in `cost potential` clauses for any `O` bound of `f`, and in bounds when `f`'s bound mentions no parameter |
| `time(f)` on a method that mutates or returns a type with potential | Undefined | Defined: `f`'s bound covers the potential |
| Who reads a type's potential | Every package | Packages that read its fields |
| Published potential bound | None | New clause `cost potential <= expression`, over the type's public methods |
| Plain bound | Covers actual cost only | Covers potential increases |
| Amortized caller of a plain callee | Counts the bound plus the net potential change | Counts the callee's bound |
| Plain caller of an amortized-only callee | Counts the bound plus the potential spent, offset by potential saved | Counts the bound plus the entry potential of each lent or transferred parameter |
| Crediting a potential decrease | Unless a blocked holder | An amortized bound credits it in every coefficient; a plain bound never does |
| A repeated `cost potential` clause | The second clause is ignored | Rejected with `RepeatedClause` |
| A capability method's bound | Covers the change in the provider's potential, whether plain or amortized | Means what any bound means, checked with the provider as `self` |
| `provide` | The enclosing plain bound pays the provider's initial potential | Charges nothing: the provider's potential was paid when it was constructed |
| A `for` loop over a cursor | `next`'s cost clauses are read, and a loop whose `next` has none that it can read is rejected as `UnreadableCursor` | `next` is called as any callee, and its contract is not read for costs |

## The interface: `prover.cost_bounds`

The module is a module of the prover package, not a package of its own:
its coefficients are `logic.Term`, and the prover's other modules are its
only users. Prover core reaches it only through its `internal`
definitions, so core never names a domination constant or a monomial.

| File | `internal` | Private |
|---|---|---|
| `cost_expression.truss` | `CostExpression`, which derives `Equal`, with `zero`, `of_exact`, `exact`, `plus`, `minus`, `times`, `most`, `positive_part`, `from_term`, `coefficient_count`, `coefficients`, `aligned_coefficients`, `with_coefficients`; `CostTermValue` | `DominationConstant`, `Monomial`, and the rest of the algebra: `coefficient`, `constant_monomials`, `is_exact`, `of_monomial`, `of_constant`, `times_monomial`, `sum`, `choose`, `constant_units`, `least` |
| `bounds.truss` | `Resource` (with `Calls`), `CallTarget`, `BoundKind`, `BoundShape`, `Bound`, `BoundOwner`, `BoundReference`, `is_exact`, `may_hold_potential`, `domination_constant` | `budget`, `charge_for`, `CallTarget.covers`, the witnesses `2^17` and `2^16` |
| `calls.truss` | `CalleeBound`, `Parameter`, `CallReach`, `TargetReach`, `CallSummary`, `CallCharge`, `charge_call` | Charge selection: `counts`, `has_bound`, `charged_kind`, `is_candidate`, `candidate_charges`, `least_charge`, `find_reach`, `charge_receiving_targets`, `select_charge`, `charges_parameter_potential` |
| `ownership.truss` | `PotentialOwners` with `for_program` and `visibility`; `PotentialVisibility` | `owner`, `has_public_fields`, `has_published_bound`, `can_read_fields` |
| `plan.truss` | `BoundPlan`, `plan_bound` | None |
| `path_cost.truss` | `PathCost` with `zero`, `charge_steps`, `charge_call`, `append`, `most`, `record_step_potential_change`, `join`, `since`, `repeated` | `difference` |
| `domination.truss` | `ParameterPotential`, `DominationGoal`, `BoundError`, `domination_for` | `Domination`, `Comparison`, `potential_term`, `spendable_entry_potentials`, `total_charge` |
| `potential.truss` | `PotentialGoal`, `nonnegative_potential_goals`, `published_bound_goals` | None |

The module uses the compiler's own types:

| Concept | Type |
|---|---|
| A term or a formula | `logic.Term` |
| A function or a type | `names.DefinitionId` |
| A bound's condition | `List[types.BoundCondition]` |
| A package | `path.Package` |

`BoundOwner` names whose constants a charge is in: a named function, a
function value, or a loop clause, `LoopClause`, identified by its
function and the clause's node.

Coefficients are compared as terms, with `identical`. Monomials are
compared by value, with `==`, which `BoundOwner` and `BoundReference`
derive: two equal monomials need not be identical values. The algebra's
contracts state the exact part and the coefficient of each monomial
that the result lists, and a result lists the monomials that its
operands list.

A `calls` bound names its target in the terms of the function that
states it: a parameter of that function, a capability, or a method of a
capability. For each target that the caller counts, a call states its
*reach*, a `CallReach`:

| Reach | Meaning | Charge |
|---|---|---|
| `Tracked(is_call_of_target, receiving_targets)` | Whether the call is itself a call of the target, and which of the callee's own targets receive it, such as the callee's parameter that the caller's function argument is passed to | One for a call of the target, plus, for each receiving target, the least of the callee's bounds that cover it |
| `Untracked` | The call may reach the target in a way that no bound states, such as through a lambda that captures it | None |

A bound on a capability covers each method of the capability, and
every other target covers only itself. Bounds of one receiving target
are alternatives, so the least is charged; the bounds of different
receiving targets add up.

`charge_call` charges one call at the point where the call is made, from
the callee's bounds evaluated with the call's arguments. It answers
`None` when no bound counts the resource, and core then charges an
unknown amount, so that a condition under which the call is never made
still proves.

A path's spendable parameters, `Parameter`, are explicit parameters and
the providers of the capabilities that the function uses. A
`ParameterPotential` lists the entry potential of a spendable parameter
that the function can read; `domination_for` reports any other as
`BoundError.UnreadablePotential`.

`CostExpression.from_term` turns a term in which callee cost terms appear
as atoms, such as an evaluated potential clause or a callee's growth,
into a cost expression. It returns `None` when the term is not a
polynomial in those atoms, for example when an atom appears in a
condition. Where an atom is listed twice, the first value counts.
`coefficients`, `aligned_coefficients`, and `with_coefficients` let core
bound, name, or replace each coefficient without naming a monomial.

## How the prover uses the module

| Part of a check | Accounting |
|---|---|
| A counter's spending | `SpentEntry.path_cost`, a `PathCost`. Own steps are charged exactly with `charge_steps`. |
| A call | `charge_matching_costs` evaluates each of the callee's matching clauses with the callee's parameters bound to the call's arguments, as a `CalleeBound` owned by the callee, and charges the call with `charge_call`. |
| A call with no bound on the counter | An unknown amount, bounded below by the least cost of the resource |
| A `<=` callee under an `==` or `<=` counter | An unknown amount between zero and the limit, so an exact bound never counts a limit as exact |
| A function value | Its type's `O(1)` bound in the constants of `BoundOwner.FunctionValue`; an inferred lambda bound, a cost expression; or an atom |
| A callee cost term, `time(f)` | An atom: `Symbol.CalleeCost` for a named function, `Symbol.MethodCost` for a trait method. Its value, recorded in the query, is `domination_constant` of `f`'s first unconditional `O` clause; a trait method on a type parameter has none. `from_term` replaces an atom by its value in a callee's growth and in a potential. |
| `time(g)` in the function's own bound | The atom, as Decisions describes: each call to `g` is charged the atom |
| A promise | `plan_bound` on the clause, `domination_for` on the exit's path cost and the readable entry potentials, and one obligation for each goal, which names the goal |
| A lambda | Its stated bound is checked as a promise. An inferred bound bounds each coefficient of the most that any exit spends, with deferred obligations at each exit. |
| A quantifier | The cost of one evaluation, `repeated` for each element, plus one step per element |
| A join | `PathCost.join`, folded over the paths, with each joined coefficient named by a fresh symbol |
| A fork left early | The exact part is a fresh amount that equals the spending of one outcome; the monomials are the most of any outcome |
| A loop | See below |
| Construction, a field write, an element write | `record_step_potential_change` for each metric counter |
| Changes forgotten after a fork or a lend | Nothing more: the code that made them was charged for them |
| A type's potential | `compute_potential`: the held exact potential, plus the monomials of the type's own clause |
| A type with a potential | `nonnegative_potential_goals`, and `published_bound_goals` when it publishes a bound |
| A callee cost term that names a member of the recursion cycle being checked | Rejected as `Construct.CalleeCostInRecursionCycle` |

A loop keeps the invariant reasoning on the exact part of each counter.
At the head, the exact part of the charged cost is a fresh amount,
bounded by the loop's clause, or by the iterations times an inferred
amount per iteration. The monomials of an iteration are bounded each on
its own over the exits, the For rule of Fistful, and the loop's exit
charges them times the iterations plus one. An `O` loop clause is
charged at the exit in the constants of its `LoopClause`.

A plain bound counts the entry potential of each parameter that it lends
or transfers to a callee with only an amortized bound. The parameter is
a root of a passed place that has an entry value, numbered in the
query's `spendable_roots`. Its entry potential is readable when the
package reads its type's fields; otherwise the type's published bound
stands for it, and with neither it is unreadable. A capability method
lends its provider, whose potential a function generic over the
capability cannot read.

## Changes to the type checkers

Both compilers make these changes. The names are stage1's; stage0 uses
the same names in OCaml's case.

| Change | Where |
|---|---|
| A callee cost term names any callee: a function parameter, a named function, a method of a type, or a trait method of a type or of a type parameter. `SpecificationCall.MethodCost`, `core.ExpressionKind.MethodCost`, and `mir.Specification.MethodCost` became `CalleeCost`. The MIR callee is a `core.Target`. | `infer`, `core`, `mir` |
| `TypesCode.UndefinedCalleeCost` rejects a callee cost term in a cost bound whose callee's bound mentions a parameter, and one in a potential whose callee has no `O` bound on that resource. `ElaboratedDefinition.metric_bounds` lists each function's unconditional bounds; it is part of the definition's contract, not of its type, so it is not in `Signature`. | `infer/clauses.truss`, the elaborator |
| `cost potential <= expression` is the type clause `TypeClauseKind.PotentialBound`. `ParserCode.PotentialBoundWithoutPotential` rejects it on a type with no potential. `TypesCode.FieldInPotentialBound` rejects a field read in it, and `PrivateInPublic` rejects a name that other packages cannot see. `TypeInterface.publishes_potential_bound` records it, and MIR lowers it beside the potential. | the parser, `infer/exported_parts.truss`, `interface`, `mir` |
| A repeated `cost potential` clause, or a repeated published bound, is rejected with `RepeatedClause`. | the parser |
| A function named only in `time(f)` counts as used, and a public clause that names a hidden function in `time(f)` is rejected as `PrivateInPublic`. | package usage, `infer/exported_parts.truss` |

The placement checks are in inference, not in `interface`, because only
inference identifies the callee. A named callee's term carries no type
arguments, since domination constants belong to a definition's clause.
How to charge a generic callee whose bound names its own type
parameters' cost terms is open.

stage0 differs from stage1 where its structure requires:

| Part | stage1 | stage0 |
|---|---|---|
| The callee that a diagnostic about a cost operand names | A `String` that the elaborator builds | The written callee's range, which the catalog quotes, since a stage0 pass does not print into a payload |
| A definition's metric bounds | `ElaboratedDefinition.metric_bounds` | `Environment.elaborated_interface.metric_bounds` |
| The evidence of `time(Element.copy)` on a type parameter | The form's evidence | The impl's evidence when there is one, and `Bound` otherwise, since `Copyable` is decided without an impl |

## The standard library and the documents

| Type | Potential in coins | Potential in callee constants |
|---|---|---|
| `Deque` | `8 * abs(f - b)` | `abs(f - b) * (time(List.split_off) + time(List.reverse) + time(List.append))` |
| `Map` | `16 * max(16 * n - s, 0)` | `4 * max(4 * n - s, 0) * time(HashIndex.grow)` |
| `ByteQueue` | `4 * start` | `2 * storage.length() * time(List.remove_range)` |
| `PendingText` | `8 * text.length()` | `text.length() * time(String.push)` |
| `Utf8Chunks` | `bytes.length() - offset` | `(bytes.length() - offset) * time(find_valid_stop)` |

`f` and `b` are the lengths of a deque's halves, `n` is a map's key count,
and `s` its slot count. A function that builds a value holding linear
potential has a linear bound, such as `Deque.from_elements`. A function
whose plain bound lent a parameter to an amortized-only callee, such as
`Map.insert`, states only its amortized bound, since a generic `List`'s
entry potential includes its elements' potential, which nothing bounds.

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

The module, the removal of blocking, the type checkers' changes, the
provers' use of the module, and the library's potentials are done in
both compilers. What remains:

1. Bound a loop's charges in callee constants over the whole loop, not
   per iteration. Fistful checks a loop as a recursive function, so a
   loop clause can be checked with the domination goals against its
   budget, as a function's bound is. Until then, amortized nested loops,
   logarithmic loops with a call, and loops whose growth per iteration
   sums to a bound fail, and with them many library proofs.
2. Decide whether a potential is per metric or counts only in time. A
   type's one potential is charged in every metric now, so a plain
   `allocations == 0` bound that builds a value with potential fails.
3. Record the change in potential of an intrinsic that has a contract,
   such as `storage_set_capacity`.
4. Count the monomials of potentials that nested fields hold.
5. Record the divergences of stage0's cost tests in `DIVERGENCES.md`.

## Decisions

| Question | Decision |
|---|---|
| The syntax of the published potential bound | `cost potential <= expression`, over the type's public methods, beside the type's `cost potential` clause |
| Whether `time(f)` in a potential may name a callee whose bound grows with several arguments | Yes, for any `O` bound. Credits of `m * time(f)` pay for a call whose growth is at most `m`. Where they fall short, the rest of the charge stays a positive coefficient, and `ConstantChargesFit` decides. The check needs no rule of its own. |
| Whether an exact bound, `<=` or `==`, counts potential | Yes, as any plain bound does: it covers the potential increase, in the exact part. Potential written in a callee's constants makes an exact bound unprovable, through `NoConstantCharges`, as it should: an exact bound cannot depend on a hidden constant. |
| What `time(g)` in a function's own bound means | An atom that stands for `g`'s charge, which is constant because `g`'s bound mentions no parameter. The function's check charges each call to `g` the atom, in the kind of `g`'s bound, so the budget stays exact and `plan_bound` applies. A caller replaces the atom with `g`'s charge through `from_term`: Fistful's composition of dominated functions. |
| A callee cost term that names a member of the recursion cycle being checked | Rejected by the prover. That member's constants are determined by the check that would use them, so the induction in "Why the goals suffice" cannot close. |
| How a capability's provider holds potential | As any value does, in Union-Find's way: a capability method's bound means what any bound means, `provide` charges nothing, and a plain caller of an amortized-only capability method counts the provider's entry potential. The rules of SPECIFICATION.md that a plain `impl` bound covers the provider's potential and that `provide` pays it are dropped: they let a plain bound hold for a call that spends saved credits, so the bound was not a bound on the actual cost. |
| Where a call's charge is computed | At the call, from the callee's clauses evaluated with the call's arguments. A summary of every call before symbolic execution could not know a growth that depends on the arguments. |
| How a call with no bound is charged | As an unknown amount, as before, so that a call made only under a condition that the solver refutes costs nothing |
| What a loop clause bounds | The exact part of the loop's spending, as before. The monomials of an iteration are bounded per iteration and multiplied by the iterations. |
| Whether forgetting changes after a fork or a lend records a potential change | No. The calls and steps that made the changes recorded them, and recording them again would count them twice. |
| The monomials of a nested field's potential | Not counted yet: `compute_potential` takes monomials only from the value's own type's clause. A plain bound that spends, through an amortized-only callee, credits that a nested field holds in callee constants is therefore not sound yet. |
