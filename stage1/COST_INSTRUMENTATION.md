# Cost instrumentation

This document designs cost checking as a transformation of MIR. A pass,
`cost_bounds.instrument`, inserts ghost code into each body after its
MIR is lowered and its ownership is checked:
- ghost counters;
- their updates at each construct;
- invariants on loops;
- assertions of the domination goals.

The prover verifies the instrumented MIR as it verifies any code, and
knows nothing of costs. This is the tick translation of Mével, Jourdan,
and Pottier: the program logic stays unchanged, and soundness is a lemma
about the translation.

The ghost code is designed in `stage1/GHOST_STATE.md` on the branch
`ghost-state`, which this design depends on and which comes first. The
model of [COST_BOUNDS.md](COST_BOUNDS.md) stays: domination constants,
cost expressions, potential in callee constants, and the domination
goals. What changes is where each rule lives, and how potential is
counted.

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
prover's core:

| Cause | Bugs |
|---|---|
| The core tracks which parameter a potential came from, and every construct that moves a value without the tracking leaks it | U4, U5, U6, U7, U12, U14, U16, U17, R7, R16, R17 |
| The core has a cost version of the verifier's own loop, join, and fork rules | R1, R2, R5, R6, R13, R14, R15, U8, U15 |
| The core decides what `time(f)` means and when it is charged | U1, U10, R8, R11, R18 |

Under this design, cost semantics is one MIR-to-MIR pass, with one rule
for each construct and no solver. It is tested by the ghost code it
inserts, which can be printed. Loops, joins, and forks of ghost counters
go through the prover's rules for locals. Potential is measured on
values at call boundaries and at the function's boundary, so nothing
tracks it. The prover never imports the pass, so no cost rule can leak
back into it.

## Where the pass runs

| Compiler | Position |
|---|---|
| stage1 | A pipeline pass between `lower_and_check_ownership` and the prover. It rewrites each body's tree in the `call_edges.MirTable`. |
| stage0 | A database fact, the instrumented body, computed from the body's MIR and what it reads through tracked views. The prover reads it in place of `body_mir`. |

`cost_bounds` leaves the prover:

| Compiler | Before | After | Depends on |
|---|---|---|---|
| stage1 | the module `prover/cost_bounds` | the package `cost_bounds` | `mir`, `type_checker`, `support` |
| stage0 | the library `stage0/prover/cost_bounds` | the library `stage0/cost_bounds` | the MIR, types, and catalog libraries |

The pipeline depends on both the pass and the prover. The prover depends
on neither the pass nor any cost rule. The cost descriptions of the
prover's catalog move to the catalog of generated checks, which
`GHOST_STATE.md` defines: one check for each domination goal, each
potential goal, a loop's clause, a cycle of constants, and a loop that
needs a clause.

### What the pass reads

| Input | stage1 | stage0 |
|---|---|---|
| The body's MIR and contract | The `MirTable` | The body and contract facts |
| A callee's contract: its cost clauses and their formulas | The `MirTable` | The callee's contract fact, through a tracked view |
| A type's clauses: its potential and published bound | The `MirTable` | The type's clauses, through a tracked view |
| A definition's recursion group | Call edges | Call edges |
| Whether a package reads a type's fields | The program's declarations | The same, through a tracked view |

In stage0, an edit to any of these instruments its dependents again. The
set is the one that call edges already records for a proof's
dependencies: callees' contracts and the clauses of the types that a
body uses.

## Ghost code

### Counters

Each cost clause of the function, and each loop `cost` clause, owns one
vector of ghost locals of type `Integer`. The vector has one counter for
the exact part and one for each monomial of domination constants that
the pass charges to the clause. A clause has its own vector because
charge selection and callee cost atoms depend on the clause: a `<=`
clause selects a callee's at-most bound, and only the clause that names
`time(g)` charges calls of `g` to that atom.

Each rule below adds to the vectors in scope for its resource. For each
clause of the function, that is the vector of the innermost enclosing
loop with a `cost` clause on the resource, or else the clause's own
vector.

### Rules

| Construct | Ghost code |
|---|---|
| Body entry | Assign every counter zero, then add 1 to the exact time counter: `pay()`. This charges every call one step, recursive calls included (U13). |
| Loop iteration | Add 1 to the exact time counter at the start of the loop's body: `pay()` |
| Construction, intrinsic, copy | After the statement, add the construct's own cost to the exact counter, from the cost model's table, which moves from the prover to the pass |
| Call of a callee outside the recursion cycle | See "Calls" below |
| Call inside the recursion cycle | Before the call, add the cycle shape at the arguments to the `CycleFactor` counter; for an amortized shape, subtract `ΔΦ` as for any call |
| Call of a function value | Its type's bound in the constants of the value, which is a parameter or a lambda of this body |
| Return | Assert each clause's goals over its counters, each with its own generated check |
| Join, early exit | Nothing: the prover's joins merge ghost locals |
| Concurrent fork | Each branch adds to its own counters, and the pass adds them to the enclosing counters after the join. Two branches never assign one ghost local, which the ghost lint checks. |
| `provide` | Nothing is charged. Calls inside see the provided place as the provider. |

### Calls

For each clause, `charge_call` selects the least of the callee's bounds
that bound its actual cost, for the clause's resource and shape. It now
receives the clause's shape, so that an exact clause is never charged a
callee's `O` bound when the callee states an at-most bound (R10). Before
the call, the pass adds the selected charge, evaluated with the
arguments as they are then:

- An `O` bound adds `max(growth, 0)` to its `Factor` counter and 1 to
  its `Offset` counter. The growth is the callee's clause formula, copied
  with its parameters bound to the call's arguments.
- A `<=` bound adds its limit. Under an `==` clause, it adds a ghost
  chosen between zero and the limit, with witness zero, so that the
  clause never counts the limit as exact.
- An `==` bound adds its limit.
- An amortized bound also subtracts `ΔΦ` over the callee's boundary. The
  pass measures the boundary's potentials into ghost locals before the
  call, and subtracts the difference after it.
- When the clause names `time(g)` and the callee is `g`, the call adds 1
  to the atom counter of `g` instead, in that clause's vector only (R11),
  and still subtracts `ΔΦ` when `g`'s bound is amortized (U1).

### Potential at the boundaries

The callee's guarantee is the potential method: an amortized bound means
`actual + ΔΦ ≤ bound` over the callee's boundary values, and a plain
bound means `actual ≤ bound`. So the callee's actual cost is at most
`bound − ΔΦ`, and every caller is charged that amount, whether the
caller's own bound is plain or amortized.

| Part of a callee's boundary | Measured before the call | Measured after the call |
|---|---|---|
| A `mut` argument | its potential | its potential |
| An `own` argument | its potential | none: the callee consumed it |
| The result | none | its potential |
| The provider of each capability that the callee uses | its potential | its potential |

At each return, a plain clause asserts its goals over its counters. An
amortized clause first adds `ΔΦ` over the function's own boundary:
`Φ(mut parameters now) + Φ(result) − Φ(parameters at entry)`. The pass
measures the parameters' potential at entry into ghost locals.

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
calls, the `ΔΦ` terms cancel, so the prover can relate the calls'
charges to the boundary.

### Potential of a value

The pass writes, for each type it measures and each monomial, a ghost
function from a value of the type to its coefficient:

| Type | Ghost function |
|---|---|
| A view | None: the potential is zero |
| A type parameter bounded by `Plain` | None: the potential is zero |
| Another type parameter | Abstract, with `ensures result >= 0` and witness zero |
| A type whose fields the function's package cannot read | Abstract, with `ensures result >= 0` and, when the type publishes a bound, `ensures result <= the published bound`. The witness is zero. |
| A storage | Defined: its slack, by the built-in model, plus the sum of its elements' potentials |
| Another record or variant type | Defined: its own `cost potential` clause, plus the potential of each field |

A ghost function is the same symbol at every call in the body, so the
potential of an unchanged value cancels between two measurements, even
when the function cannot read it.

A clause that names callee cost terms must be a polynomial in them. The
pass checks that on the clause's MIR. It then reads the coefficient of
each monomial by copying the clause with each `time(f)` replaced by 0 or
1, and combining the copies by inclusion–exclusion. The atom `time(g)`
stands for `g`'s domination constant under its `O` clause, and for the
limit under a `<=` or `==` clause (R8). An atom is resolved under the
call's instantiation: if `g`'s instantiated bound mentions a parameter,
the atom has no value, and the pass rejects the term at the use (U10).

### Loops

A loop with a `cost` clause is a local recursive function whose
specification is the clause, as in Fistful.

| Place | Ghost code |
|---|---|
| Before the loop | Assign the clause's counters zero |
| The loop's clauses | A ghost invariant: the clause's goals over its counters, against its budget at the head, which is the cost of the loop so far |
| Every way out of the loop: the normal exit, a `break`, a `return` from inside it | Assert the goals at the exit's values, then add the clause's charge to the enclosing vectors: its `Factor` and `Offset` counters for an `O` clause, its limit for a `<=` clause |
| Inside the loop | Charges go to the clause's counters, not to the enclosing vectors |

The prover's loop rule preserves the invariant, so the clause bounds
the loop's whole cost, which is what SPECIFICATION.md says it does (R1,
R2, R5, R6, R14, R15). A `return` from inside the loop is one of its
exits, so the loop's cost reaches the function's goals (U8, U15).

A loop without a clause charges the enclosing vectors directly. The
prover havocs their values at the head, so the pass records each
counter's value before the loop in a ghost local, and adds an invariant:

| Loop | Ghost invariant |
|---|---|
| A counted loop whose per-iteration charges do not mention a value that the loop changes | Each counter's change since entry equals the iteration index times the per-iteration charge. This is exact, so the exit needs no constants of its own. |
| A loop with a `decreases` measure, whose per-iteration charges are at least zero and do not mention a value that the loop changes | Each counter's change since entry is at most the measure's decrease since entry times the per-iteration charge, since each iteration decreases the measure by at least one |
| Any other loop that charges a counter | None. The pass asserts `false` at the loop, with a check that asks for a `cost` clause, which is then the right advice (D2). |

### Lambdas

A lambda with a stated bound is instrumented as a function, with its own
counters and goals, and its call is charged that bound. A lambda without
one is open: see the open questions.

### Types

For each type with a potential, the pass emits a ghost body that the
prover verifies once. Its parameter is a value of the type that meets
the type's invariants, and it asserts:

| Assertion | Check |
|---|---|
| Each coefficient of the type's own potential is at least zero | `NegativePotential` |
| Each coefficient of the published bound is at least the coefficient of the whole potential: the type's own clause and its fields' (U9) | `PublishedBoundBelowPotential` |

A published bound reads the type's public methods through their
contracts, not their proofs of cost. Call edges list the published bound
apart from the potential, as a dependency on those contracts, which is
not a cycle in the proof (R9).

### Order of constants

The pass builds the graph of constants: an edge from `f` to `g` when
`f`'s charges, or a potential that `f` changes, name `g`'s constants. No
choice of constants satisfies a cycle in that graph (U3), so the pass
asserts `false` at the term that closes the cycle, with its own check. A
callee cost term that names a member of the function's recursion cycle
is the shortest such cycle, so it is rejected this way, not reported as
unsupported (D4).

## What leaves the prover

| Responsibility | From | To |
|---|---|---|
| Which parameters a call spends, and when potential changes | `list_lent_parameters`, `record_potential_change`, the write-back in `write_through_place`, constructions in `values.truss` | Removed: potential is measured at boundaries |
| The potential of a value | `potentials.truss` | The pass, as ghost functions |
| The cost of each construct | `compute_intrinsic_amount`, `compute_construction_amount`, `spend_copy`, `spend_loop_step`, `spend_wait_for_tasks`, `spend_quantifier` | The pass |
| Reading cost clauses into bounds | `costs.truss`, `CostCounter`, `CostResource`, `CostCounting`, `Charge`, `SpentEntry` | The pass |
| A call's charge, `calls` reach, function values | `compute_callee_amount`, `charge_matching_costs`, `reach_capability_through`, `compute_function_value_amount` | The pass |
| Callee cost terms | `compute_callee_cost`, `find_order_clause`, `compute_method_cost`, `query.callee_cost_values`, `query.own_bound_atoms` | The pass |
| Loops, joins, forks, lambdas, quantifiers of costs | `loop_costs.truss`, the cost parts of `kernel.truss` and `forks.truss`, `check_lambda_exits`, `spend_quantifier` | The prover's rules for ghost locals |
| Bounding cost expressions | `find_cost_bound`, `rewrite_choices_as_most` | Removed |
| Cost promises and their goals | `cost_promises.truss`, `list_domination_formulas` | The pass, as ghost assertions |
| Expected costs | `check_expected_promise` | The pass |
| Cost state | `SymbolicState.spent`, `conditional_counters`, the cost fields of `Query` | Ghost locals |
| Reading `cost` clauses, loop `cost` clauses, and `time(f)` | Throughout the core | Nowhere in the prover |

## Soundness

The argument has two parts, as the tick translation's does:

1. **Adequacy of the instrumentation.** On every path of the original
   body, the actual cost is at most the counters' value under the
   function's constants. The proof is by induction on the path, from
   the rules above and the callees' guarantees.
2. **The goals.** The asserted goals imply the stated bound once the
   function's constants are chosen after its callees'. This is
   COST_BOUNDS.md's "Why the goals suffice", unchanged.

The prover's soundness is used as it is, as Iris's is.

## Tests

| Level | Tests | Runs |
|---|---|---|
| The pass, one rule | A body in, and the ghost statements that the rule inserts out, such as "a call of an `O(n)` callee adds `max(n, 0)` to its `Factor` counter before the call" | stage0's suites; stage1's `truss test -C stage1/toolchain/cost_bounds`, with MIR built in the test |
| The ghost lint | Every instrumented body in the tests passes `GHOST_STATE.md`'s lint | The same |
| Programs | The bug hunt's tests: each states the behavior the design requires, and fails now | `prover_tests` in stage0, the probes in stage1 |

Printing an instrumented body shows what cost checking asks the prover
to prove, which is the first step in reading a failure.

## Bugs this does not address

| Bug | Where it is fixed |
|---|---|
| U2: `mentions_parameter` ignores value generics | Inference |
| X1: `time(Element.copy)` crashes stage1 | Inference |
| A1, A2, A3: invalid clauses accepted | Inference |
| R3: one potential in every metric | A decision: the pass writes one ghost function for each type, metric, and monomial, so it supports a potential per metric, or one in time only |
| U18: nested closures and providers | Open: a function value's cost must not depend on state that its calls change, and no rule states that yet |
| R4: a contracted intrinsic's slack | The cost model charges `storage_set_capacity` exactly, and the boundary measures the storage's slack |
| R19: solver step limits | Unchanged |

## Open questions

1. Whether a potential is per metric or in time only (R3).
2. Whether loops without a clause get synthesized invariants, or every
   loop with charges needs a clause, as in Fistful.
3. How a lambda without a stated bound is charged where its cost is
   counted. Either the prover gains a general bound over a body's exits
   for a ghost result, or such a lambda needs a stated bound.
4. How a function value whose captures its callee cannot see is charged,
   and how a provider in a function generic over the capability is
   charged (U18).
5. How expected costs are stated as counters.

## Order of work

1. Ghost state, from `GHOST_STATE.md`, as its own pull request.
2. Move `cost_bounds` out of the prover, and write the pass rule by rule,
   with its tests.
3. Run the pass between ownership and the prover, and remove from the
   prover everything that the table "What leaves the prover" lists.
4. Make the bug hunt's tests pass.

Each step lands in stage0 first, then in stage1 from these documents,
for the reasons `GHOST_STATE.md` gives: stage0's whole-program tests run
here, and the integration is where the bugs were.
