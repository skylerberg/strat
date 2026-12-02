# Cost obligations

This document designs the next form of cost checking. The module
`prover.cost_bounds` takes a function's MIR and returns a plan: ghost
counters, how each construct changes them, the invariants each loop
keeps, and the obligations that must hold. A new module,
`prover.obligations`, defines the plan. The prover's core verifies the
plan with the machinery it already uses for functional properties, and
holds no cost semantics of its own.

The model of [COST_BOUNDS.md](COST_BOUNDS.md) stays: domination
constants, cost expressions, potential in callee constants, and the
domination goals. What changes is where each rule lives, and how
potential is counted.

## Sources

| Source | What this design takes from it |
|---|---|
| Mével, Jourdan, Pottier, *Time Credits and Time Receipts in Iris* (ESOP 2019) | The tick translation: a program transformation inserts `tick` into the program, and the unchanged program logic verifies the result. Soundness is a lemma about the translation, apart from the logic. |
| Charguéraud, Pottier, *Union-Find with Time Credits* (JAR 2017) | `pay()` at the start of every function body and loop body; loops encoded as recursion; every operation keeps `Φ + advertised ≥ Φ' + actual`. |
| Guéneau, Charguéraud, Pottier, *A Fistful of Dollars* (ESOP 2018) | A loop is checked as a recursive function with its own specification. A function's constants are chosen after its callees', so the order of constants is well-founded. |
| Carbonneaux, Hoffmann, Shao, *Compositional Certified Resource Bounds* (PLDI 2015) | Potential as a function of the program state, for imperative code. Cost rules are local; their side conditions are proved separately by an ordinary verifier. A call is analyzed from the callee's summary alone. |
| Haslbeck, Nipkow, *Hoare Logics for Time Bounds* (TACAS 2018) | Verification condition generators for the potential-based logic and for separation logic with time credits, both sound and complete. |
| Hoffmann, Das, Weng, *Towards Automatic Resource Bound Analysis for OCaml* (POPL 2017) | Rule A:App: a call consumes exactly its arguments' potential and returns the result's; nothing else in the context takes part. |

## Why

The bug hunt on the branch `potential-ownership` found two bugs in
`cost_bounds`, R10 and U11, and most of the rest in the cost code of the
prover's core.

| Cause | Bugs |
|---|---|
| The core tracks which parameter a potential came from, and every construct that moves a value without the tracking leaks it | U4, U5, U6, U7, U12, U14, U16, U17, R7, R16, R17 |
| The core has a cost version of the verifier's own loop, join, and fork rules | R1, R2, R5, R6, R13, R14, R15, U8, U15 |
| The core decides what `time(f)` means and when it is charged | U1, U10, R8, R11, R18 |

Under this design, cost semantics is one function from MIR to a plan.
It has one rule for each construct, has no solver, and is tested by the
plan it returns. Loops, joins, and forks of ghost counters go through
the verifier's rules for locals. Potential is measured on values at call
boundaries and at the function's boundary, so nothing tracks it.

## A plan, not a list

A list of obligations is not enough. Cost accumulates along each path
and through each loop. An obligation at a function's exit must mention
the cost of the path that reached it, and only the verifier enumerates
paths. So `cost_bounds` returns what the tick translation inserts:
updates of ghost counters at program points, invariants for loops, and
obligations over the counters and the program's values. The core
interprets the plan as it runs the MIR.

The plan is kept beside the MIR, keyed by MIR identifiers, and the MIR
does not change.

| Alternative | Why not |
|---|---|
| `cost_bounds` returns instrumented MIR with ghost locals and ghost statements | MIR is shared with code generation, moves, and call edges, which would all have to ignore the ghost code. A ghost assert would need the prover's catalog to say why it exists, so MIR would depend on the prover. |
| `cost_bounds` returns only obligations, with the cost of each path written as a closed term | A loop's or a join's cost has no closed term without an invariant or a path condition, which only the verifier has. This is the duplication that the design removes. |
| `cost_bounds` decides pass or fail itself | Bounds depend on values that only contracts establish, such as `ensures` lengths and loop invariants. Deciding them needs the verifier. |

## Modules

| Module | Depends on | Holds |
|---|---|---|
| `prover.catalog` | `support`, `type_checker` | Descriptions of obligations for diagnostics, with new reasons for a cycle of constants and for a loop that needs a `cost` clause |
| `prover.obligations` | `mir`, `type_checker`, `prover.catalog` | `Plan` and what it is made of: program points, ghosts, terms, conditions, effects, loop invariants, obligations |
| `prover.cost_bounds` | `prover.obligations`, `mir`, `type_checker`, `prover.catalog` | The cost semantics: `plan_function`, `plan_type`, the cost algebra, charge selection, the domination goals |
| `prover.core` | the modules above, `prover.logic`, `prover.solver` | Symbolic execution, evaluation of terms, and the interpreter of plans |

Neither `obligations` nor `cost_bounds` depends on `logic`. A term of a
plan names MIR values at a program point; only the core turns it into a
`logic.Term`. The file `core/obligations.truss`, which holds the core's
`oblige` and deferred obligations, is renamed `core/discharge.truss`, so
that one name means one thing.

## The module `prover.obligations`

### Program points

| Point | Where |
|---|---|
| `Entry` | Before the body's first statement |
| `BeforeCall(call)` | After a call's arguments are evaluated, before the callee runs |
| `AfterCall(call)` | After the callee returns and its `mut` arguments are written back |
| `AfterStatement(origin)` | After a construction, an intrinsic operation, or a copy |
| `LoopEntry(loop)` | Before a loop's first iteration |
| `LoopHead(loop)` | Where a loop's invariants are assumed |
| `IterationEnd(loop)` | At the back edge |
| `LoopExit(loop, origin)` | At each way out of a loop: the normal exit, a `break`, or a `return` from inside it |
| `Return(origin)` | At each return of the body, the implicit one included |

```truss
internal type ProgramPoint =
  | Entry
  | BeforeCall(call: UInt64)
  | AfterCall(call: UInt64)
  | AfterStatement(origin: core.Origin)
  | LoopEntry(loop: UInt64)
  | LoopHead(loop: UInt64)
  | IterationEnd(loop: UInt64)
  | LoopExit(loop: UInt64, origin: core.Origin)
  | Return(origin: core.Origin)
```

`call` is `mir.Call.node`, `loop` is `mir.Loop.node`, and `origin` is a
statement's `core.Origin`.

### Values, terms, and conditions

```truss
internal type Moment =
  | Before
  | After

internal type Value =
  | Operand(operand: mir.Operand)
  | Entry(local: UInt64)
  | Argument(call: UInt64, position: UInt64, moment: Moment)
  | Result(call: UInt64)
  | Provider(capability: names.DefinitionId)

internal type Binding(parameter: UInt64, value: Value)

internal type AtomValue(callee: core.Target[mir.Operand], value: Int64)

internal type Term =
  | Integer(value: math.BigInteger)
  | Ghost(ghost: UInt64)
  | Read(value: Value)
  | Sum(terms: List[Term])
  | Difference(left: Term, right: Term)
  | Product(left: Term, right: Term)
  | AtLeastZero(term: Term)
  | Choose(condition: Condition, when_true: Term, when_false: Term)
  | Clause(formula: mir.Formula, bindings: List[Binding], atoms: List[AtomValue])
  | SumOverElements(sequence: Value, element: UInt64, body: Term)
  | PotentialOf(value: Value, value_type: types.Type, metric: language.Metric, monomial: UInt64)
  | HiddenPotential(value: Value, value_type: types.Type, metric: language.Metric, monomial: UInt64)
  | Summary(lambda: UInt64, ghost: UInt64, bindings: List[Binding])

internal type Condition =
  | AtMost(left: Term, right: Term)
  | Equal(left: Term, right: Term)
  | All(conditions: List[Condition])
  | Never
```

Ghosts and monomials are numbers that `cost_bounds` assigns; the core
needs no other name for them.

| Term | The core evaluates it as |
|---|---|
| `Read(value)` | The value's term at the point. `Provider(capability)` is the provided place inside a `provide` block for the capability, and the function's own provider elsewhere. |
| `Clause(formula, bindings, atoms)` | The formula, with its parameters bound and each callee cost term in it replaced by the given integer |
| `SumOverElements` | A sum over a sequence's elements, with the core's model of sequences |
| `PotentialOf` | A function symbol defined by the plan's `PotentialDefinition` for the type, applied to the value |
| `HiddenPotential` | An uninterpreted function of the value, at least zero |
| `Summary(lambda, ghost, bindings)` | The most that the lambda's body leaves in `ghost` over all its exits, with the lambda's parameters bound |

### Effects, invariants, and obligations

```truss
internal type GhostKind =
  | Ordinary
  | Accumulator

internal type GhostDeclaration(ghost: UInt64, kind: GhostKind)

internal type Effect =
  | Add(ghost: UInt64, amount: Term)
  | Set(ghost: UInt64, value: Term)
  | Havoc(ghost: UInt64)
  | Assume(condition: Condition)

internal type Located[Item](at: ProgramPoint, item: Item)

internal type LoopInvariant(loop: UInt64, condition: Condition, reason: catalog.Obligation)

internal type Obligation(at: ProgramPoint, condition: Condition, reason: catalog.Obligation)

internal type PotentialDefinition(
  value_type: types.Type,
  metric: language.Metric,
  monomial: UInt64,
  self_local: UInt64,
  body: Term,
)

internal type Plan(
  ghosts: List[GhostDeclaration],
  effects: List[Located[Effect]],
  invariants: List[LoopInvariant],
  obligations: List[Obligation],
  potentials: List[PotentialDefinition],
)
```

A plan rejects a program before anything is proven, such as a cycle of
constants, with an obligation whose condition is `Never` and whose
reason says why. The core reports it as it reports any failed
obligation, at its point.

### What the core does with a plan

| Plan item | The core |
|---|---|
| A ghost | Keeps it as a local of the symbolic state under a new key `LocalKey.Ghost(ghost)`, starting at zero. Joins merge it as they merge any local. A loop havocs the ghosts that the plan changes inside it. |
| An accumulator | At the join of a concurrent fork, adds each branch's change instead of choosing one branch's value, since every branch runs. A branch that a race cancels contributes its change at the point of cancellation. |
| An effect | Applies it at its point, in the order of the plan. |
| A loop invariant | Adds it to the loop's invariants: obliged at `LoopEntry` and `IterationEnd`, assumed at `LoopHead`. |
| An obligation | Evaluates the condition at its point and passes it to `oblige` with its reason. |
| A potential definition | Defines a function symbol for the type, with the body as its definition, as it does for specification functions. |
| `Summary` | Records each ghost's value at every exit while it verifies a lambda's body, and defines the summary as their most. |

The core runs one plan for each function body, and `plan_type`'s plan
once for each type that has a potential.

## The module `prover.cost_bounds`

### Interface

```truss
internal type CostProgram(
  contract_of: (fn(names.DefinitionId) -> Option[mir.Contract]),
  clauses_of: (fn(types.Type) -> Option[mir.TypeClauses]),
  recursion_group_of: (fn(names.DefinitionId) -> List[names.DefinitionId]),
  owners: PotentialOwners,
)

internal fn plan_function(
  definition: names.DefinitionId,
  tree: mir.Tree,
  contract: mir.Contract,
  program: CostProgram,
) -> obligations.Plan

internal fn plan_type(value_type: types.Type, clauses: mir.TypeClauses, program: CostProgram) -> obligations.Plan
```

The core supplies `CostProgram` from its context. `cost_bounds` does not
depend on `core`.

The algebra stays: `CostExpression`, `BoundShape`, `BoundReference`,
`charge_call`, and the domination goals. A coefficient becomes an
`obligations.Term` instead of a `logic.Term`, and a goal becomes an
`obligations.Condition`. `charge_call` also receives the caller's
shape, so that an exact caller is never charged a callee's `O` bound
when the callee states an at-most bound (R10).

### Counters

Each cost clause of the function, and each loop `cost` clause, owns one
vector of ghost counters: one for the exact part, and one for each
monomial of domination constants that the plan charges it. A clause has
its own vector because charge selection and callee cost atoms depend on
the clause: a `<=` clause selects a callee's at-most bound, and only the
clause that names `time(g)` charges calls of `g` to that atom.

A potential is a cost expression too. `PotentialOf(value, type, metric,
monomial)` is its coefficient for one monomial.

### Rules

Each rule adds effects at its point to the vectors in scope for its
resource. For each clause of the function, that is the vector of the
innermost enclosing loop with a `cost` clause on the resource, or else
the clause's own vector.

| Construct | Effect |
|---|---|
| Function entry | `pay()`: the exact time counter gets 1. This charges every call one step, recursive calls included (U13). |
| Loop iteration | `pay()`: the exact time counter gets 1 at `LoopHead`. |
| Construction, intrinsic, copy | The construct's own cost in the exact counter, from the cost model's table, which moves from the core to `cost_bounds` |
| Call of a callee outside the recursion cycle | For each counted resource, `charge_call` selects the least of the callee's bounds that bound its actual cost, evaluated with `Argument(call, position, Before)`. An `O` bound adds `AtLeastZero(growth)` to its `Factor` counter and 1 to its `Offset` counter. A `<=` bound adds its limit, or under an `==` clause, a havocked ghost between zero and the limit. An `==` bound adds its limit. An amortized bound also adds `−ΔΦ` over the callee's boundary. |
| Call inside the recursion cycle | The cycle shape at the arguments in the `CycleFactor` counter, and `−ΔΦ` for an amortized shape |
| Call of a function value | Its type's bound in the constants of the value, which is a parameter or a lambda of this body; for a lambda without a stated bound, `Summary` |
| `time(g)` in the clause's own bound | Each call of `g` adds 1 to the atom counter of `g`, in that clause's vector only (R11), and `−ΔΦ` when `g`'s bound is amortized (U1) |
| Join, early exit | None: the core's join merges the counters |
| Concurrent fork | None: the counters are accumulators |
| `provide` | Nothing is charged. Calls inside see the provided place as the provider. |

### Potential at the boundaries

The callee's guarantee is the potential method: an amortized bound means
`actual + ΔΦ ≤ bound` over the callee's boundary values, and a plain
bound means `actual ≤ bound`. So the callee's actual cost is at most
`bound − ΔΦ`, and every caller is charged that amount, whether the
caller's own bound is plain or amortized.

| Part of a callee's boundary | Before | After |
|---|---|---|
| A `mut` argument | `Argument(call, position, Before)` | `Argument(call, position, After)` |
| An `own` argument | `Argument(call, position, Before)` | none: the callee consumed it |
| The result | none | `Result(call)` |
| The provider of each capability that the callee uses | `Provider(capability)` | `Provider(capability)` |

At each `Return`, a plain clause obliges its goals over its counters. An
amortized clause adds `ΔΦ` over the function's own boundary first:
`Φ(mut parameters after) + Φ(result) − Φ(parameters at entry)`.

This needs no record of where potential went. A value moved into a local,
aliased by a `match mut`, captured by a lambda, or passed `own` is
measured where a callee receives it, whatever its path to the call
(U4, U5, U6, U7, U16, U17). A construction, a field write, a drop, or a
view changes nothing by itself: the function's own boundary measures
the result (U12, R7, R16, R17).

It is sound from the callees' guarantees alone. The sum of the calls'
charges and the function's own steps bounds its actual cost on every
path. A plain clause bounds that sum; an amortized clause bounds it plus
the function's own `ΔΦ`. When the same values pass through several
calls, the `ΔΦ` terms cancel, so the solver can relate the calls'
charges to the boundary.

### Potential of a value

`cost_bounds` expands the potential of a value of type `T` structurally,
into the plan's `PotentialDefinition` for `T`:

| `T` | Potential |
|---|---|
| A view | Zero |
| A type parameter bounded by `Plain` | Zero |
| Another type parameter | `HiddenPotential` |
| A type whose fields the function's package cannot read | `HiddenPotential`, with `Assume(HiddenPotential ≤ published bound)` at the point of use when the type publishes one |
| A storage | Its slack, by the built-in model, plus `SumOverElements` of the elements' potential |
| Another record or variant type | Its own `cost potential` clause, plus the potential of each field |

A clause that names callee cost terms must be a polynomial in them.
`cost_bounds` checks that on the clause's MIR. It then reads the
coefficient of each monomial by evaluating the clause at valuations of
its atoms that are 0 or 1 (`Clause` with `atoms`), by
inclusion–exclusion. The atom `time(g)` stands for `g`'s domination
constant under its `O` clause, and for the limit under a `<=` or `==`
clause (R8). An atom is resolved under the call's instantiation: if
`g`'s instantiated bound mentions a parameter, the atom has no value,
and the term is rejected at the use (U10).

### Loops

A loop with a `cost` clause is a local recursive function whose
specification is the clause, as in Fistful.

| Point | Effect or condition |
|---|---|
| `LoopEntry` | `Set` the clause's counters to zero |
| Loop invariant | The clause's goals over its counters, against its budget at the head: the cost of the loop so far |
| `LoopExit`, every way out | Oblige the goals at the exit's values, then add the clause's charge to the enclosing vectors: its `Factor` and `Offset` counters for an `O` clause, its limit for a `<=` clause |
| Inside the loop | Charges go to the clause's counters, not to the enclosing vectors |

The verifier's loop rule preserves the invariant, so the clause bounds
the loop's whole cost, which is what SPECIFICATION.md says it does (R1,
R2, R5, R6, R14, R15). A `return` from inside the loop is one of its
exits, so the loop's cost reaches the function's goals (U8, U15).

A loop without a clause charges the enclosing vectors directly. Their
values at the head are havocked, so the plan needs an invariant:

| Loop | Invariant |
|---|---|
| A counted loop whose per-iteration charges do not mention a value that the loop changes | Each counter's change since entry equals the iteration index times the per-iteration charge. This is exact, so the exit needs no constants of its own. |
| A loop with a `decreases` measure, whose per-iteration charges are at least zero and do not mention a value that the loop changes | Each counter's change since entry is at most the measure's decrease since entry times the per-iteration charge, since each iteration decreases the measure by at least one |
| Any other loop that charges a counter | None. The plan obliges `Never` at the loop, with a reason that asks for a `cost` clause, which is then the right advice (D2). |

### Lambdas

A lambda with a stated bound is planned as a function, and its call is
charged that bound. A lambda without one is planned as a function with
counters and no goals, and a call of it is charged `Summary`, with the
lambda's parameters bound to the call's arguments. The summary includes
`−ΔΦ` of the lambda's callees over values the lambda received, so a
lambda cannot hide a parameter's spent potential (U6).

### Types

`plan_type` returns obligations at the type's definition, over a value
that meets the type's invariants:

| Obligation | Reason |
|---|---|
| Each coefficient of the type's own potential is at least zero | `NegativePotential` |
| Each coefficient of the published bound is at least the coefficient of the whole potential: the type's own clause and its fields' (U9) | `PublishedBoundBelowPotential` |

A published bound reads the type's public methods through their
contracts, not their proofs of cost. `call_edges` lists the published
bound apart from the potential, as a dependency on those contracts,
which is not a cycle in the proof (R9).

### Order of constants

`cost_bounds` builds the graph of constants: an edge from `f` to `g`
when `f`'s charges or a potential that `f` changes name `g`'s
constants. A cycle in that graph is a problem, since no choice of
constants satisfies it (U3). The plan obliges `Never` at the term that
closes the cycle. A callee cost term that names a member of the
function's recursion cycle is the shortest such cycle, so it is
rejected this way, not reported as unsupported (D4).

## What leaves the core

| Responsibility | From | To |
|---|---|---|
| Which parameters a call spends, and when potential changes | `list_lent_parameters`, `record_potential_change`, the write-back in `write_through_place`, constructions in `values.truss` | Removed: potential is measured at boundaries |
| The potential of a value | `potentials.truss` | `cost_bounds`, as `PotentialDefinition`; the core keeps `SumOverElements` and the storage model |
| The cost of each construct | `compute_intrinsic_amount`, `compute_construction_amount`, `spend_copy`, `spend_loop_step`, `spend_wait_for_tasks`, `spend_quantifier` | `cost_bounds`, as effects |
| Reading cost clauses into bounds | `costs.truss`, `CostCounter`, `CostResource`, `CostCounting`, `Charge`, `SpentEntry` | `cost_bounds` |
| A call's charge, `calls` reach, function values | `compute_callee_amount`, `charge_matching_costs`, `reach_capability_through`, `compute_function_value_amount` | `cost_bounds` |
| Callee cost terms | `compute_callee_cost`, `find_order_clause`, `compute_method_cost`, `query.callee_cost_values`, `query.own_bound_atoms` | `cost_bounds` |
| Loops, joins, forks, lambdas, quantifiers of costs | `loop_costs.truss`, the cost parts of `kernel.truss` and `forks.truss`, `check_lambda_exits`, `spend_quantifier` | The core's rules for locals, with the plan's invariants |
| Bounding cost expressions | `find_cost_bound`, `rewrite_choices_as_most` | Removed |
| Cost promises and their goals | `cost_promises.truss`, `list_domination_formulas` | `cost_bounds`, as obligations |
| Expected costs | `check_expected_promise` | `cost_bounds`, as obligations over expected counters |
| Cost state | `SymbolicState.spent`, `conditional_counters`, the cost fields of `Query` | Ghost locals of the plan |

The core keeps symbolic execution, evaluation of terms, `oblige`, the
solver, and the interpreter of plans.

## Tests

| Level | Tests | Runs |
|---|---|---|
| `cost_bounds`, one rule | A MIR fragment built in the test, and the effects or obligations that the rule returns, such as "a call of an `O(n)` callee adds `max(n, 0)` to its `Factor` counter after the call" | `truss test -C stage1/toolchain/prover`, with no solver |
| `cost_bounds`, a whole function | Source through the pipeline to MIR, and the plan | `probes`, and the stage0 suites |
| The core's interpreter | A hand-written plan over a small body: ghosts join, loops preserve invariants, accumulators add | The prover's tests |
| Programs | The bug hunt's tests: each states the behavior the design requires, and fails now | `prover_tests` in stage0, the probes in stage1 |

## Bugs this does not address

| Bug | Where it is fixed |
|---|---|
| U2: `mentions_parameter` ignores value generics | Inference |
| X1: `time(Element.copy)` crashes stage1 | Inference |
| A1, A2, A3: invalid clauses accepted | Inference |
| R3: one potential in every metric | A decision: `PotentialOf` already takes a metric, so the plan supports a potential per metric, or one in time only |
| U18: nested closures and providers | Open: a function value's cost must not depend on state that its calls change, and no rule states that yet |
| R4: a contracted intrinsic's slack | The cost model's table charges `storage_set_capacity` exactly, and its result's potential is measured at the boundary |
| R19: solver step limits | Unchanged |

## Open questions

1. Whether a potential is per metric or in time only (R3).
2. Whether a counted loop without a clause gets its synthesized invariant,
   or every loop with charges needs a clause, as in Fistful.
3. How a function value whose captures its callee cannot see is charged,
   and how a provider in a function generic over the capability is
   charged (U18).
4. How expected costs are stated as counters: one expected counter for
   each random choice, or a counter over the seed.

## Order of work

1. Add `prover.obligations` and the core's interpreter of plans, tested
   with hand-written plans.
2. Write `plan_function` and `plan_type`, rule by rule, with the module
   tests above.
3. Switch the core to plans, and remove what the table "What leaves the
   core" lists.
4. Make the bug hunt's tests pass.
5. Port to the other compiler. AGENTS.md makes changes in stage0 first,
   since it builds and tests faster, and the bug hunt's tests run there.
