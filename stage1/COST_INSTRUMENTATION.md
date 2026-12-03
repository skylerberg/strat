# Cost instrumentation

Cost checking is one MIR-to-MIR pass, `cost_bounds.instrument`. It runs
after a definition's MIR is lowered and its ownership is checked, and it
inserts ghost code into the definition's tree:
- ghost counters, and a charge to them at each construct that costs;
- ghosts that hold potentials and the values of inputs;
- invariants on loops;
- assertions of each cost clause's goals.

The prover verifies the instrumented tree as it verifies any code. It
reads no cost clause and holds no cost rule. This is the tick
translation of Mével, Jourdan, and Pottier: the program logic is
unchanged, and soundness is a lemma about the translation.

This document is the specification of the pass. SPECIFICATION.md states
the rules for users; "Language changes" lists what this design changes
there. Ghost state is specified in `GHOST_STATE.md`.

## Sources

| Source | What this design takes from it |
|---|---|
| Mével, Jourdan, Pottier, *Time Credits and Time Receipts in Iris* (ESOP 2019) | The tick translation: a transformation inserts `tick`, and the unchanged logic verifies the result. Soundness is a lemma about the translation. |
| Charguéraud, Pottier, *Verifying the Correctness and Amortized Complexity of a Union-Find Implementation* (JAR 2017) | `pay()` at the start of every function body and loop iteration. Potential is a function of a value, hidden behind the type's abstraction. Every operation keeps `Φ + advertised ≥ Φ' + actual`. A loop's invariant holds the credits for the rest of the loop, and the credits left when it ends return to the code after it. |
| Guéneau, Charguéraud, Pottier, *A Fistful of Dollars* (ESOP 2018) | Domination: `O(g)` hides a cost function, `c * g + d` for constants fixed per definition, which callers use only through that shape. A definition's constants are chosen after its callees'. A loop is a local recursive function, specified by the state it starts from. The recursion cycle is checked by the substitution method. Credits are integers: a negative balance is sound as long as it is returned, not discarded. |
| Carbonneaux, Hoffmann, Shao, *Compositional Certified Resource Bounds* (PLDI 2015) | Potential as a function of program state, stated at each loop head: a loop's `cost` clause is that potential. A call is analyzed from the callee's summary alone. Cost rules are local; their side conditions are discharged by an ordinary verifier. |
| Hoffmann, Das, Weng, *Towards Automatic Resource Bound Analysis for OCaml* (POPL 2017) | Rule A:App: a call consumes its arguments' potential and returns its result's; nothing else in the context takes part. |
| Haslbeck, Nipkow, *Hoare Logics for Time Bounds* (TACAS 2018) | Verification conditions for the potential method, discharged by an ordinary verifier. The `while` rule: the potential at the head pays for the body and the potential at the next head, `Φ(s) ≥ cost(body) + Φ(s')`. |
| Leino, Rümmer, *A Polymorphic Intermediate Verification Language: Design and Logical Encoding* (TACAS 2010), and Dafny's `old@L` | A front end reads a value at an earlier point, Dafny's `old@L(e)`, Why3's `e at L`, by copying it into a snapshot variable at that point. A variable declared without a value starts arbitrary, so the snapshot needs no initial value. |
| Johnsson, *Lambda Lifting* (FPCA 1985) | A lifted function's parameters are the free variables of its body, computed from the body, not listed by hand. |
| Gulwani, Mehra, Chilimbi, *SPEED: Precise and Efficient Static Estimation of Program Computational Complexity* (POPL 2009); Sinn, Zuleger, Veith, *A Simple and Scalable Static Analysis for Bound Analysis and Amortized Complexity Analysis* (CAV 2014) | A loop's ranking function bounds the iterations left, so a loop whose iterations each cost a constant needs no written bound: its potential is its measure. |

## Departures from the sources

Every rule of this design follows a source above, except these:

| Rule | The sources | This design | Why |
|---|---|---|---|
| The constants of an `O` clause | They exist: a person chooses them (Fistful, Isabelle), a solver finds them (a linear program in automatic amortized analysis, counterexample-guided search in resource-guided synthesis), or the user writes them | The language fixes them: a clause's coefficients must stay within `2^17 * max(g, 0) + 2^16` | One proof for each definition, with no search. Sound by "Why the goals suffice", but incomplete: a definition whose constants are larger is rejected. Truss's integers are bounded, so a loop over an integer type narrower than 17 bits counts as constant. |
| Expected costs | The expected runtime calculus and expected potential compute an expectation through each random choice | The average, over every seed, of the definition's plain bound that names the seed | It reuses the plain bound's proof; a definition must state its cost for each seed |
| A `for` loop's refund | The credits left at a loop's exit return to the code after it, stated over the loop's final state | A clause that reads the loop's variable or `visited` gets no refund | The prover's loop rule binds those names only at the loop's heads; the code after the loop cannot read them |
| Potential | Every resource may hold potential | Only `time` holds potential | Decided: allocations are counted as a worst case |

## The model

### Resources

| Resource | What it counts |
|---|---|
| `time` | Steps: one for each call, paid at the callee's entry; one for each loop iteration, paid at its start; and the length of the storage that a linear intrinsic operation walks. Straight-line code between two steps costs nothing more, since its length bounds it. |
| `allocations` | Heap blocks: one for each construction of an indirect variant, each non-empty text or element literal that is copied, and each block that a callee's bound counts |
| `allocated_bytes` | The bytes of those blocks. Under an `O` clause each block counts one unit, since its size is a constant of its type. Under `<=` or `==` it counts the block's size. |
| `calls(target)` | Calls that reach `target`: a function parameter, a capability method, or a capability |

### Bounds

| Clause | Guarantee, for every input |
|---|---|
| `cost R O(g)` | `actual ≤ c * max(g, 0) + d`, for constants `c, d ≥ 0` of the clause |
| `cost R <= e` | `actual ≤ e` |
| `cost R == e` | `actual == e` |
| `cost amortized time O(g)` | `actual + Φ(after) − Φ(before) ≤ c * max(g, 0) + d`, over the definition's boundary |
| `cost expected R O(f)` | The average of `actual` over every seed is at most `c * max(f, 0) + d`, with the constants of the definition's plain bound on `R` |

`c` and `d` are the clause's *domination constants*, its `Factor` and
`Offset`. No caller learns their values. A plain bound is a worst case:
it says nothing of potential. A definition that leaves potential for its
callers to spend states an amortized bound, which counts that potential.

### Owners, monomials, and atoms

An *owner* holds domination constants:

| Owner | Constants |
|---|---|
| A clause of a named function or method | `Factor` and `Offset` of each `O` clause |
| A lambda of a definition | `Factor` and `Offset` of each `O` clause it is checked against |
| A loop of a definition | `Factor` and `Offset` of each `O` clause it has |
| The recursion cycle of a definition | `CycleFactor` |

A *monomial* is a product of constants of owners that are fixed before
the definition being checked. The empty monomial `ε` is the exact part.

An *atom* is a value that the definition's bound may name but cannot
bound: an input that no constant of the definition can absorb.

| Atom | Value |
|---|---|
| `time(visit)` for a function-value parameter whose type states an `O` bound or none | The domination constant of whatever function the caller passes |
| `time(K.method)` for a capability method reached through the definition's own provider | The domination constant of the caller's provider's method |
| `time(T.method)` for a trait method of a type parameter `T`, whose trait states an `O` bound or none first | The domination constant of the instantiation's method. When the trait first states a `<=` or `==` bound, `time(T.method)` is that limit, as `time(g)` is for a named callee. |
| `time(g)` that a clause of the definition names, for a callee `g` whose bound mentions no parameter | `g`'s charge as that clause selects it; one atom for each clause, since a plain and an amortized clause select different bounds. The term names the callee it resolves to: a function, an `impl`'s method that a trait method of a concrete type reaches, or a derived `impl`'s method. A call that resolves to the same callee is charged the atom. |

An atom is a ghost that the pass chooses at entry, at least one for a
`time` atom and at least zero for any other, with the floor as its
witness. Every call pays one step at its entry, so any bound on a call's
`time` is at least one, and a bound such as `O(n * time(f))` covers the
steps of the loop that calls `f`. A charge is therefore a
sum, over monomials, of a coefficient times the monomial, and a
coefficient is a value that may mention atoms.

The distinction is what makes domination sound. The constants of an
owner fixed earlier are bounded by one `K` that is chosen before the
definition's own constants, so the definition's constants absorb them.
An atom is an input: callers choose it, so no constant of the definition
bounds it, and a bound covers it only by naming it. A charge in a
function value's constants is therefore never absorbed into a constant
bound (U18).

### Potential

A potential counts in `time` only. Every value `v` of type `T` has a
potential `Φ_T(v) = Σ_m Φ_{T,m}(v) * m`, one coefficient for each
monomial `m`.

| Type | `Φ_{T,m}` |
|---|---|
| A view, a function value, `Plain`, or a type with no potential clause anywhere in its fields | Zero, and no ghost function |
| A type parameter not bounded by `Plain` | Abstract, with `ensures result >= 0`, for `m = ε` only: the whole potential as a value, since its monomials are its instantiation's |
| `intrinsic.Storage[E]` | Defined: for `ε`, the slack `max(2 * length − capacity, 0)` plus the sum of `Φ_{E,ε}` over the elements; for any other `m`, the sum of `Φ_{E,m}` over the elements |
| `Array[E, n]` | Defined: the sum of `Φ_{E,m}` over the elements |
| A record or variant type whose fields the measuring package reads | Defined: the coefficient of `m` in the type's `cost potential` clause, plus `Φ_{F,m}` of each field |
| Any other type that holds potential | Abstract, with `ensures result >= 0`, and `ensures result <= ` the coefficient of `m` in the type's published bound when it publishes one |
| A type whose potential is defined through itself | Abstract, as above: a ghost function calls only earlier functions |

A package reads a type's potential exactly when it reads the type's
fields, decided by the predicate that checks a field access, so the two
can never disagree (U11).

An abstract potential is sound because it is constrained only by facts
of the real one: a proof that holds for every function meeting those
facts holds for the real one. A generic callee's guarantee holds for
every `Φ_T` at least zero, so a caller may use it with its own
instantiation's potential.

### The boundary

The boundary of a callee is the set of values whose potential its
amortized guarantee covers. One function computes it from the callee's
signature, and both the callee's own goals and every caller's charge use
it, so the two cannot disagree.

| Part | Before the call | After the call |
|---|---|---|
| A `mut` parameter | its potential | its potential |
| An `own` parameter | its potential | none: the callee consumed it |
| A read-only parameter | none | none: the callee cannot change it |
| The result | none | its potential |
| The provider of each capability that the callee uses | its potential | its potential |
| A captured variable that a lambda modifies | its potential | its potential |

`ΔΦ = Φ(after) − Φ(before)`, coefficient by coefficient.

The potential of the definition's own provider of a capability `K` has
no MIR value. The pass keeps it in a ghost, `provider(K)`, chosen at
least zero at entry and chosen again, at least zero, after every call
that lends that provider. A provider bound in a `provide` block is a
value of the body, and its potential is measured as any value's.

### Domination goals

A clause's accounts hold, for each monomial `m`, its coefficient `C_m`.
Let `A = Σ_{m ≠ ε} max(C_m, 0)` and `B = C_ε`.

| Clause | Budget | Goals |
|---|---|---|
| `O(g)` | `b = L * (2^17 * max(g, 0) + O_r)` | `AllChargesFit`: `A + max(B, 0) ≤ b` |
| `<= e` | `e` | `NoConstantCharges`: `A ≤ 0`; `ExactChargesFit`: `B ≤ e` |
| `== e` | `e` | `NoConstantCharges`: `A ≤ 0`; `ExactChargesEqual`: `B == e` |

An amortized clause first adds `ΔΦ` over its boundary to its accounts.

`L` is the definition's *literal scale*: the product of `1 + |c|` over
the integer literals `c` with `|c| ≥ 2` in the definition's code and in
the terms its charges and loop entries write, the formulas of the
callee clauses it charges included. It is a constant of the definition's
text, so a constant cost of any size, such as a loop of a million
iterations, or a callee's `O(1000000 * n)`, fits a bound that leaves the
constant out. A member of a recursion cycle has `L = 1`, so that its
goal and the shape a call in the cycle charges are the same.

`O_r` is the region's *offset*: `2^16` for a definition or a lambda,
and `2^(16 − k)` for a loop `k` deep in its definition or lambda, at
least 1. A region's offset exceeds a nested loop's, so a loop in the
recursion cycle, charged its own shape, leaves the enclosing region room
for its steps.

### Why the goals suffice

Let `K ≥ 1` bound every constant of an owner fixed earlier that the
accounts mention, and `d` the highest degree of their monomials. Each
monomial lies between `0` and `K^d`, and a negative coefficient only
lowers the total, so the actual cost is at most `B + K^d * A`. The goal
`A + max(B, 0) ≤ b` gives both `A ≤ b` and `A + B ≤ b`, so

```text
B + K^d * A = (A + B) + (K^d − 1) * A ≤ b + (K^d − 1) * b = K^d * b
```

so the cost is `O(g)` with `Factor = K^d * L * 2^17` and
`Offset = K^d * L * O_r`. Atoms are values, so this holds for every
value of them, and `L` is fixed by the definition's text, so it is no
input. For `<=` and `==`, `A ≤ 0` makes every monomial's coefficient
at most zero, so the actual cost is at most `B`.

In a recursion cycle, let `K` and `d` cover every monomial except
`CycleFactor`, and `C = max(1, K^d)`. A call in the cycle is charged
`CycleFactor` times the shape at its arguments, and the induction
hypothesis bounds its cost by `C` times that shape. Valuing
`CycleFactor` as `C`, the same calculation bounds the cost by `C * b`,
the hypothesis at the caller's arguments. Each member's shape has its
own offset, and the call is charged the callee's shape, so a loop of the
cycle and the definition around it need not share one. The induction closes on two
conditions, which the pass enforces:
- `CycleFactor` appears only in monomials of degree one: an in-cycle
  charge is the shape alone, and a lambda, whose time a callee
  multiplies, makes no call in the cycle.
- No monomial names a constant of a member of the cycle (D4, U3).

A loop that makes a call in the cycle, directly or through a nested
loop, is itself a member of the cycle: a loop is a local recursive
function. Its own constants would otherwise absorb `CycleFactor`, which
is valued after them. Its goals are checked as any member's, and its
exit is charged `CycleFactor` times its shape, so the same induction
covers it.

## Data model

| Type | Meaning |
|---|---|
| `Owner` | `ClauseOf(definition, clause)`, `LambdaOf(definition, body)`, `LoopOf(definition, node)`, `Cycle` |
| `Constant` | `Factor(owner)`, `Offset(owner)`, `CycleFactor` |
| `Monomial` | A sorted list of constants; the empty list is `ε` |
| `Atom` | `FunctionValue(parameter, resource)`, `ProviderMethod(capability, method, resource)`, `TypeParameterMethod(parameter, method, resource)`, `OwnBound(clause, callee)` |
| `Shape` | `Order(budget)`, `AtMost(limit)`, `Exactly(limit)`, each a formula |
| `Clause` | resource, shape, `is_amortized`, condition, owner, origin, and `is_default` |
| `Region` | a function body, a lambda body, or a loop, with its clauses, its boundary, and its enclosing region |
| `Account` | for one clause, a ghost for each monomial charged to it, created when first charged; each starts at zero |
| `Charge` | a list of a monomial and a coefficient term |
| `Term` | An integer or Boolean expression over ghosts, the clauses' ghost functions, and the values it reads: `Read(v)` and `Prior(v)` in a ghost statement, `Measured` in a potential's ghost function |
| `Site` | Where the pass emits ghost code, and the values set there: before a call, the call's arguments; after it, also its result and its changed parts |

A region's clauses are fixed before its code is instrumented. Every
construct charges the innermost region, and a region charges its
enclosing region only at its exits. Each clause of the region selects
its own charge from a construct, so a clause never sees a charge chosen
for another (R11).

### Reading the body's values

A ghost statement reads values of the body it is in, and the prover
reads each of them where the statement runs. A value read where it is
not set is a compiler bug, and a value read after a call has changed it
is a wrong charge, so the model makes neither expressible:

| Term | Value |
|---|---|
| `Read(v)` | The operand `v` where the statement runs |
| `Prior(v)` | At a call, the operand `v` as it was just before the call |
| `Measured` | In a potential's ghost function, the value whose potential it is |

A clause's ghost function takes only the parameters that its formula
reads, so a charge reads only the values that its callee's bound depends
on, and a constant bound reads none of the call's arguments.

A term names the values it reads; nothing else lists them. The pass
derives a ghost statement's arguments from its term, one for each
distinct operand that the term reads, as lambda lifting derives a
lifted function's parameters from its free variables. A statement
therefore reads exactly the values its term uses, and no positional
parameter can point at the wrong one.

Each site offers only the values that are set where its statements go:

| Site | Values offered |
|---|---|
| A call | `Prior` of each argument; `Read` of the result and of the values measured after the call |
| An rvalue | `Read` of its operands, before the assignment |
| An executable quantifier | `Read` of its range's bounds; `Read` of its body's operands only inside the check that no charge reads one (`QuantifierCostVaries`), so none reaches the statement |
| A loop | `Read` of the places it measures, each defined at the loop's entry |
| A cursor's `next`, which the prover runs at the loop's head | `Read` of the measured places at the start of the body, and `measured` for their potential before the call. No statement runs between the end of an iteration and the head's `next`, so no `Prior` is offered, and a bound of `next` that reads the cursor has no value there. |
| A return | `Read` of the returned value and of the `mut` parameters |

A call's charges go after the call, and after the providers that the
call changed are chosen again, so that a charge reads the potential the
call left. Before the call, the pass copies each value that the charges
read through `Prior` into a ghost, the snapshot a front end makes for a
labelled `old`: a `mut` argument has changed, and an `own` argument is
gone, after the call. So a callee's bound is always evaluated at the
arguments it was called with, and no charge is placed by whether it
reads the result.

### Where a local is bound

The MIR library states the one rule for where a local is bound: `Bound`
in stage0 and `BoundLocals` in stage1. The prover's reader implements
it, the pass reads it to choose where its statements go, and a validator
checks it. A source local is one variable across a definition's bodies
and formulas, as the prover keys it, and a temporary is one within its
body:

| Point | Bound locals |
|---|---|
| A body's entry | Its parameters and captures, and the locals that its resumed exits return |
| A nested body's entry, such as a `proof` block's, and a formula's | Its own entry locals, or a formula's parameters, and the enclosing body's source locals bound where the statement reads it |
| After an assignment, a call, or a lend that writes a whole local | That local too |
| After a `Choose` or a `provide` | Its target too |
| After `Dead` | Not the locals it ends |
| After `Live` | No change: `Live` starts a local's storage, not its value |
| A join of paths | Each local bound on a path that reaches it |
| A loop's head, and after a `for` loop | The locals bound before the loop, after a `for` loop's count |
| The start of a `for` loop's body, and its sequence element and clauses | Those, and its part and the locals its bindings bind |
| After a `while` loop | The join of its condition's failure, through `failed`, and its `break`s |

A formula or a nested body runs in the enclosing body's state without its
temporaries, so it reads the enclosing source locals bound where its
statement is; those it names as parameters are bound there too. A join keeps a local that any path binds, as the prover's
reader does; definite assignment, which keeps only a local that every
path binds, would reject trees that the reader reads today.

The validator checks every read in a tree that reaches the prover, once
after lowering and once after the pass, and reports a read of an unbound
local as a compiler bug at the statement that reads it.

The pass walks a body with the set of bound locals and offers a site only
the locals bound there. Its statements for a loop's entry go before the
loop's statement, so before a `for` loop's count is computed; the ghost
that holds the count is assigned at the end of the count's block. A loop
measures only the places it changes that are bound before its statement: a local introduced inside the loop starts each
iteration anew, so it carries no potential from one iteration to the
next, and it is not bound at the loop's head.

A jump leaves scopes, and lowering ends them just before the jump,
inner scopes first: each scope's loans end, then its locals are `Dead`.
A loop's remeasurement at a jump that leaves the loop goes where control
leaves the loop: before the first `Dead` that ends a local bound at the
loop's entry, or at the jump when none does. Earlier, a `Dead` of a local
lent `mut` inside the loop has not yet written its value back to a
measured place; later, a measured local may be dead. The loop's exit
charge and goals read only ghosts, and go at the jump.

### A body's end

A body is built only through `make_body`, which rejects a body whose end
control reaches: lowering ends every path with a jump, and the prover
reads a body as left only by one. `reaches_end` is the MIR library's one
definition of falling through: a jump does not, a `Choose` does when one
of its arms does, a `provide` does when its body does, and every other
statement does. In stage0 the body record is private to the MIR library.
Truss has no type whose fields others can read but not construct, so in
stage1 the validator also checks that no body's end is reachable.

## Ghost MIR additions

Three additions to ghost MIR, each free of cost semantics, in both
compilers:

| Addition | Semantics | Why it is needed |
|---|---|---|
| `arguments` on `GhostAssign`, `GhostChoose`, `GhostAssert`, and a generated `Invariant` | Operands of the enclosing body, read where the statement or the loop head is, bound in order to the formula's parameters. With no arguments, parameters bind to the locals they name, as now. The pass derives them from the statement's term. | A formula cannot read the body's temporaries, and a call's arguments and a loop's cursor are often temporaries |
| `Specification.GhostSum(function, elements)` | The sum of a ghost function over the elements of a storage or an array | A storage's potential is the sum of its elements' potentials |
| A ghost function's `substitution` | Maps the type parameters of the definition that wrote its formula to this definition's types | A callee's clause is written over the callee's type parameters |
| A ghost declared without an initial value | Starts with an arbitrary value of its type, as a variable declared without a value does in Boogie | A snapshot of an argument has a type, such as a type parameter, that no formula can construct, and the pass assigns it before any read |

## Instrumentation

The pass instruments every definition whose code states a cost: a
clause of the definition, of a lambda's function type, or of a loop. It
walks every body of such a definition, so a loop's clause is checked
wherever the loop is, in a definition or lambda that states no clause
of its own. It also instruments every type that states a potential. A
region with no clause has no accounts, and its calls are not charged.

### Body entry

| Ghost code | Reason |
|---|---|
| Declare one ghost for each atom that a clause names, chosen at least zero | The definition is checked for every value of its inputs |
| Declare `provider(K)` for each capability `K` that the definition uses, chosen at least zero | Its provider has no MIR value |
| For an amortized clause, declare `Φ_m(boundary at entry)` as ghosts, with the boundary values as their initial formulas | `ΔΦ` at return |
| For each clause, declare the entry values of the parameters its budget reads | The budget is a function of the inputs, read at return |
| Add 1 to the exact `time` account of every `time` clause | `pay()`: every call costs one step, a recursive call included (U13) |
| Evaluate each clause written in the definition once, to a value it discards, with each callee or callback cost term read as 1 | The prover checks that each operation in the clause is defined, such as an index in bounds, under the definition's `requires`. A cost term occurs only as a factor, so reading it as 1 hides no operation; the prover reads no cost term. A clause that reads `result` has no value at entry and is not checked here. A clause inherited from a trait's method is not checked in the `impl`, as the prover does not check an inherited `ensures` there. |
| For a clause written in the definition that names `time(g)` of the definition or of a member of its recursion cycle, `CycleOfConstants` | The bound would name its own constants (D4) |

The pass makes every charge before it builds a goal that a charge can
reach: it charges `pay()` before it walks the body, and it walks the
body in program order. A goal lists the accounts that exist when it is
built, so a charge made later would be missing from it.

### Statements

The match over statement kinds has no wildcard arm, so a new kind is a
compile error in the pass until it states its rule.

| Statement | Ghost code |
|---|---|
| `Assign` | The rvalue's charge, from "Rvalues" |
| `Call`, `Lend` | The call's charge, from "Calls" |
| `Choose` | Nothing; its blocks are instrumented, and the prover joins their accounts |
| `While` | See "Loops" |
| `For` | See "Loops" |
| `Fork` | Nothing; the prover composes the branches' ghost updates in order, so each branch's charges add |
| `Provide` | Nothing; calls inside lend the provided value as the provider |
| `Resume`, `Yield` | Nothing |
| `Jump(Return)` | Exit every enclosing loop, innermost first, then assert the definition's goals; see "Returns" |
| `Jump(Break)`, `Jump(Continue)` | See "Loops" |
| `Jump(Cancel)`, `Jump(Unreachable)`, `Jump(WrittenUnreachable)`, `Jump(Todo)` | Nothing |
| `Live`, `Dead`, `LoanStart`, `LoanEnd`, `Assert`, `Echo`, `AssertByBitVector` | Nothing |
| `GhostAssert`, `GhostAssign`, `GhostChoose`, `Proof`, `EvaluatedAssert` | Nothing; specification code costs nothing |

### Rvalues

| Rvalue | `time` | `allocations` | `allocated_bytes` |
|---|---|---|---|
| `Operation` | By `Intrinsic.classify_cost`: zero when constant; the length of the storage at its operand when linear; when unbounded, a check that fails | By `classify_cost` | By `classify_cost` |
| `Construct` of an indirect variant | 0 | 1 | 1 unit under `O`; under `<=` or `==`, the check `UnknownBlockSize` |
| `Construct` of any other type, `Array`, `Compare`, `Not`, `IsVariant`, `Convert`, `Operand`, `FunctionValue`, `Lambda`, `ValueParameter` | 0 | 0 | 0 |
| `Copy` of a text or element literal | 1 | 1 when not empty | 1 unit under `O` when not empty; under `<=` or `==`, the text's length, and for elements the check `UnknownBlockSize` |
| `Copy` of any other value | The charge of a call of the type's `copy`; see "Calls" | The same | The same |
| `Specification(Quantified)` over a range or collection | See "Executable quantifiers" | | |
| Any other `Specification` | Never in a body; a compiler bug | | |

### Executable quantifiers

A quantifier over a range or a collection runs like a loop with no
state. In a body, lowering makes it a `for` loop marked as a quantifier,
which the prover reads as a quantifier and not as a loop, so it never
checks that loop's invariants; the pass charges it here and puts no
ghost code inside it. A quantifier its body is pure, so it changes nothing that a later iteration
reads. Every charge of its body counts: each call, selected as for any
call, each rvalue, and each nested quantifier. Each element is charged
one step plus those charges, so the quantifier charges
`count * (1 + charge)` to its region, where `count` is the size of its
range. A charge that reads the bound variable or a local that the body
assigns differs between elements, and is the check
`QuantifierCostVaries`. A charge inside a branch of the body is counted
as if the branch always ran, which bounds the cost from above but not
exactly, so under an `==` clause it is the check `ExactChargesEqual`.

### Calls

#### The target

| Target | Charged by |
|---|---|
| A named function or method | Its clauses on the resource, with its parameters bound to the call's arguments |
| A derived method, or the `copy` of a type that is `Copyable` by its fields | One step, plus the same method on each field, where a field's `copy` is charged as a `Copy` of the field; a copy of an indirect variant also allocates its block, as its `Construct` does. A scalar's method is the one step. A type that the expansion reaches again is defined through itself and has no bound, a check that fails. A type whose fields are hidden from the definition's module, such as an `opaque` type of another module, is not expanded: the call has no bound by its fields, as such a type's potential is read only through its published bound. `time(T.method)` of such a method, as a caller values it, is the same sum over the type's fields, the largest over a sum type's variants; it has no value when a field's has none, as for a storage, whose copy costs its length, or when the expansion reaches the type again. |
| `Copy` of a view, or of a `Plain` value | Nothing: a copy of a view views the same value. The copied type is the copy's result, so a view nested in it, as in `List[view String]`, stays a view. |
| A copy of a `List`, a `String`, an `Array`, or a storage | One step, plus a step and the element's `copy` for each element. A `List`'s or `String`'s length and capacity are its public `length()` and `capacity()`, so the charge holds in every package, as the specification states it; a storage's are its intrinsic length and capacity, and an `Array`'s length is its size. At most one allocation for the copy's block, none for an `Array`, plus each element's; `capacity` units of `allocated_bytes` under `O`, and the check `UnknownBlockSize` under `<=` or `==`. Each part bounds the cost from above, so under an `==` clause the charge is a ghost chosen between 0 and it, as for a callee's `<=` bound. |
| An intrinsic | Its clauses in `intrinsic_contracts`, as any callee. An intrinsic whose cost a potential pays, such as `storage_set_capacity`, states an exact bound, so coins pay for it (R4). |
| A capability method through a `provide` block | The provided `impl`'s clauses, in its constants |
| A capability method through the definition's own provider | The method's declared clauses, with `time(K.method)` as an atom |
| A function value passed as an argument: a lambda | The lambda's clause on the resource, the one it is checked against: a `<=` or `==` clause, stated by its function type or the default `<= 0` or `== 0` under an exact clause of the definition, is charged its limit; an `O` clause, or none, is charged in the lambda's constants. A lambda passed inside another lambda's body takes its stated limit only, since its defaults are the definition's. |
| A function value passed as an argument: a named function | Its clauses |
| A function value that is a parameter, or a capture of one | Its type's literal bound, or the atom `time(visit)` when the type states `O` or nothing. An argument held in a temporary, as the operands of a call of several arguments are, is the value of the one assignment to the temporary, since a function value never changes. |
| A trait method of a type parameter `T` | Its trait's `<=` and `==` bounds on the resource, selected as a named function's, with `Self` and the trait's parameters bound to the call's types; the atom `time(T.method)` when the trait states only `O` or nothing |
| Any other function value | Unknown: a check that fails |
| A member of the definition's recursion cycle | See "Recursion" |

#### Selecting a bound

For each clause of the region, the pass selects one of the callee's
bounds on the clause's resource. The candidates depend on the clause:

| Region's clause | Candidates, in order of preference |
|---|---|
| `O`, plain | The callee's plain bounds; if none, its amortized bounds |
| `O`, amortized | The callee's amortized bounds; if none, its plain bounds |
| `<=` | The callee's `<=` and `==` bounds |
| `==` | The callee's `==` bounds; if none, its `<=` bounds |

A callee's `expected` bounds are never candidates. Among the candidates
of the first group that has any, the charge is the one with the least
growth at the call's arguments, the first stated on a tie, so a call
counts the least of its callee's bounds (R5, R10). A bound with a
`when` condition is a candidate where its condition holds. The pass
writes the choice as a conditional charge, so each account's increment
is one formula. Where no candidate's condition holds, or there is no
candidate, the pass asserts the negation of the region clause's
condition with the check `CallHasNoBound`, so an exact clause never
counts an `O` callee and an unbounded call fails at the call.

#### The charge of a selected bound

| Selected bound | Charge, with the callee's parameters bound to the arguments before the call |
|---|---|
| `O(g)` | `max(g, 0)` to `Factor(owner)`, and 1 to `Offset(owner)` |
| `<= e` under a `<=` clause, `== e` | `e` to `ε` |
| `<= e` under an `==` clause | A ghost chosen between 0 and `e`, so an exact clause never counts a limit as exact |
| Amortized `O(g)` | As `O(g)`, minus `ΔΦ` over the callee's boundary |
| Any bound of `g`, under a clause that names `time(g)` | The atom `time(g)` to `ε`, minus `ΔΦ` when the selected bound is amortized (U1, R11) |

A callee's clause becomes a ghost function: its parameters stay
positional, and the pass rewrites each read of `result`, of `old(...)`,
and of a callee cost term into an added parameter. The ghost function
carries the call's substitution. A callee cost term in a callee's clause
is resolved at the call:

| Term in the callee's clause | Value at the call |
|---|---|
| `time(f)` for a function parameter `f` | The charge of the function passed for `f`: a lambda's or named function's constants, or the caller's own atom |
| `time(T.method)` for a type parameter `T` | The instantiation's method: its constants, its exact limit (R8), or the caller's own atom when the instantiation is the caller's type parameter. A method charged by fields has no value, since its charge depends on the value |
| `time(g)` for a named callee | `g`'s constants, or its exact limit (R8) |

A term whose instantiated bound mentions a parameter has no value, and
the pass asserts the check `CalleeCostUndefined` where the clause is
used (U10). So has a term whose bound reaches the same callee again
through its own callee cost terms, such as `f` bounded by `time(g)` and
`g` by `time(f)`: each would be defined through itself. Inference guarantees that callee cost terms in a clause
occur only as factors of its summands, at most once in each, so the
clause is multilinear in them. The pass reads the coefficient of each
monomial by evaluating the clause's ghost function with each term set
to 0 or 1 and combining the values by inclusion and exclusion.

#### Potential at a call

When the selected bound is amortized, the pass measures the callee's
boundary before the call, through `Prior`, and after it, through `Read`,
and subtracts the difference from each `time` account. A plain bound is
charged as stated: the potential the callee leaves is counted where the
caller's own boundary or loop measures it. After any call that lends the definition's own provider, the
pass chooses `provider(K)` again, at least zero.

#### `calls`

A call counts 1 toward `calls(target)` when it is a call of the target.
For each of the callee's own targets that receives the region's target,
such as the callee's parameter that the region passes its target to,
the call counts the callee's selected `calls` bound on that receiving
target; the bounds of different receiving targets add. A call that may
reach the target in a way that no bound states, such as through a
lambda that captures it, is the check `UntrackedCall`. Inside a
`provide` block, a call of the provided capability reaches the provided
`impl`, so it counts 0 toward the definition's provider, unless the
`impl` uses the counted capability, which is `UntrackedCall`.

A call may reach a counted capability's method in three ways, and each
is `UntrackedCall` unless a bound states the count:

| The callee | Reaches the counted method |
|---|---|
| Uses the counted capability | Directly |
| Is a capability method whose declaration uses it | Through whichever implementation provides the method |
| Uses another capability whose provider's `impl` uses it | Through that provider |

Under a `calls` clause that counts a function parameter, a call through
a function value that is not a parameter may be a call of the counted
one, so it is `UnknownFunctionValue`.

### Function values

A call of a function parameter is charged its type's bound on the
clause's metric, or its atom when the type states only an `O` bound or
none. An expected bound is an average, not a bound on one call, so it is
never charged. An `==` clause counts the call only when the type fixes
its cost: an `==` bound, or `<= 0`, since no cost is negative. Any other
`<=` bound or an atom bounds the call from above, and the call may spend
less, so it is `UpperBoundOnly`.

### Derived methods

A derived method is charged by its fields (D5). A derived `Default` gets
a field with a written default by evaluating that default, so it charges
the default's code in place of the field type's `Default`. The default's
code is walked as its own body, and its charges may read none of its
values; one that does is `CallHasNoBound`.

### Waiting for tasks

A `concurrent` block or a `concurrent for` loop waits for its tasks,
which may take any time, so under a `time` clause it is `WaitsForTasks`.
It charges no allocations and no calls.

### Loops

A loop's written clause is also read once at each head as an invariant
that always holds, with each cost term read as 1, so the prover checks
that each operation in it is defined on entry and after each iteration.

A loop is a region and a local recursive function, as in Fistful. Its
`cost` clause states the potential of the loop's state at a head, as in
the quantitative Hoare logic of Carbonneaux, Hoffmann, and Shao: at each
head, before a `while` condition is evaluated or a cursor's `next` is
called, the clause bounds the cost of the rest of the loop. The code
around the loop pays the clause's value on entry, and gets back what the
loop leaves unspent when it ends, as the credits left in a loop's
invariant return to the code after it in a proof with time credits.

The loop's guarantee is amortized over the places it changes: those that
`list_changed_places` lists for its condition and body and that are
defined at its entry, a cursor loop's cursor, and the `provider(K)`
ghosts that calls in the loop choose again.

#### A loop's clauses

| Loop | Clauses |
|---|---|
| A loop with a `cost` clause on the resource | Its clauses |
| Any loop with no clause on a resource that the enclosing region counts with a `<=` or `==` clause | The default clause `cost R <= 0` or `cost R == 0`, of the enclosing clause's shape. A clause of zero needs no count of the iterations. |
| A `for` loop over a range or a collection, with no clause on a resource that the enclosing region counts with an `O` clause | The default clause `cost R O(n * s)`, where `n` is the loop's count and the potential at a head is `n` minus the iterations started, times `s` |
| Any other loop with one integer `decreases` measure `m`, whose `when` condition the enclosing clause's implies, with no clause on a resource that the enclosing region counts with an `O` clause | The default clause `cost R O(m * s)`: its potential at a head is the measure times `s` |
| Any other loop with no clause on a resource that the enclosing region counts with an `O` clause | The check `LoopNeedsCostClause`, asserted before the loop (D2) |

`s` is the loop's *scale*: one plus each atom that the loop charges to
the default clause, other than a provider's potential. A loop whose
iterations each make a constant number of steps, of calls in constants
fixed earlier, and of charges of each atom, meets its default: the
measure drops by at least one in each iteration, so the potential drops
by at least `s`, and each iteration's charges are at most `2^17 * s`.
The atoms are known only once the body is walked, so `s` is a ghost,
assigned before the loop when the loop is finished; a `return` inside
the loop charges the exit by reading the ghost. Charges that a `while`
condition makes to its `pending` account carry their atoms with them
when they are transferred to the loop.

#### The clause's value

`Φ` is the clause's value at a point, and `E` its value on entry.

| Point | Value | Inputs |
|---|---|---|
| Entry | `E`, assigned to a ghost before the loop | Each variable defined before the loop, at its value there; a range loop's variable as the range's start; `visited` as `Sequence.empty()` |
| A head | `Φ(head)`, in the loop's invariant | Bound by the prover's loop rule: a range loop's variable as the next index, `visited` as the values of prior iterations |
| An exit | `Φ(exit)`, the refund | Defined for a *refundable* clause, one that reads only variables defined before the loop. A `while` loop's normal exit takes the value at the head where its condition failed, captured at the start of each evaluation of the condition, since the condition may change the clause's inputs. Any other exit takes the value where it leaves. Zero for a clause that is not refundable. |

A default `O(n * s)` clause of a counted loop has `E = n * s` and
`Φ(head) = (n − iterations) * s`, and is not refundable, so the code
around the loop is charged its count. A default `O(m * s)` clause of a
measured loop is the potential `m * s`, refundable when the measure
reads only variables defined before the loop, so a scan
`while index < to && ... decreases to - index` is charged
`(to − from) − (to − result)`. Its measure drops only where an iteration
ends, so at a `break` or `return` inside the body the iteration under
way has not yet paid; such an exit refunds `(m − 1) * s`, one
iteration's share less, and its goals and its charge read that refund. A
`continue` returns to the head, and refunds `m * s`. A default `== 0`
clause is zero everywhere.

A refundable clause's value is returned exactly, so it may be negative,
as credits are integers in Fistful: a potential such as
`(count - position) * t - results.length()` charges a loop by the output
it produces. A clause that is not refundable has its remainder
discarded, and a negative remainder would create credit, so its values
count as at least zero. Below, `E⁺` and `Φ⁺` are `max(E, 0)` and
`max(Φ, 0)` for a clause that is not refundable, and `E` and `Φ` for a
refundable one:

| Shape | Goals, at a head and at a `break` or `return` | Charge to the enclosing region at an exit |
|---|---|---|
| `O(g)` | `A + max(B, 0) ≤ b`, with `b = L * (2^17 * (E⁺ − Φ⁺) + O_r)` | `E⁺ − Φ(exit)⁺` to `Factor(loop)`, 1 to `Offset(loop)` |
| `<= e` | `A ≤ 0`, `B + Φ⁺ ≤ E⁺` | `E⁺ − Φ(exit)⁺` to `ε` |
| `== e` | `A ≤ 0`, `B + Φ⁺ == E⁺` | `E⁺ − Φ(exit)⁺` to `ε` |

`A` and `B` are taken over the loop's accounts plus `measured − entry`,
and every exit also charges `−(measured − entry)`. A loop in the
recursion cycle charges `CycleFactor` times its shape,
`2^17 * (E⁺ − Φ(exit)⁺) + O_r`, instead, with `L = 1`. At a normal exit the goals
follow from the invariant at the head where the loop stopped, so they
are not asserted again.

The charge is made at the exits, not on entry: every path through the
loop leaves by an exit, and the accounts are sums, so the two are
equal. At an exit the charge can read a default clause's count, which a
cursor loop computes inside the loop statement.

#### Ghost code

| Place | Ghost code |
|---|---|
| Before the loop | Zero the loop's accounts. Measure `Φ(changed places)` into `entry` ghosts and into `measured` ghosts. Assign each default clause's scale, then `E` for each written and measured clause. |
| The loop's invariant | Generated, with the changed places as arguments: `measured == Φ(changed places)`, and each clause's goals with `Φ(head)`. |
| Start of each iteration | At the start of the body, add 1 to the exact `time` account of each `time` clause: `pay()`. The prover runs a `for` loop's bindings again to bind its variable on entry, at the head, and after each iteration, so the bindings carry no ghost code: their charges go at the start of the body with `pay()`. |
| A `while` condition | Its charges go to a `pending` account. At the start of the body, add `pending` to the loop's accounts; in the loop's `failed` statements, add it to the enclosing region's, so the final test is outside the loop's cost. Before the condition, capture `Φ` of each refundable clause. The prover havocs at the loop's head only what an iteration that returns to the head changes: `failed` runs once, after the loop, and a path of the condition or the body that ends in a `return`, or in a `break` of the loop, never reaches the head, so the enclosing accounts that these add to keep their values from before the loop. |
| A `for` loop's implicit calls | `count` and the collection's `element` are charged as calls: `count` to the enclosing region before the loop, `element` to the loop at the start of each iteration |
| A `for` loop over a cursor | The call of `next` is charged as any call, at the start of the body. The prover runs it at the head, before the body, so its change in potential is `Φ(changed places)` at the start of the body minus `measured`, which holds their potential at the head. Its final call, which returns no element, is charged to the enclosing region after the loop in the same way, unless the loop left by `break`, which a `broke` ghost records. |
| End of each iteration, and `continue` | Set `measured` to `Φ(changed places)`. |
| `break` | As at the end of an iteration, then assert the goals with `Φ(exit)`, then set `broke`. The goals are inserted when the loop is finished: a statement later in the body creates its account later in the walk, and on this path that account holds the charges of earlier iterations, so a goal emitted at the `break` would miss them. |
| After the loop | Charge the enclosing region. |
| `return` from inside the loop | As at the end of an iteration, charge the enclosing region, then do the same for the next enclosing loop (U8, U15). Each loop's goals are inserted before the `return` when that loop is finished, for the reason given for `break`, after the charges of the loops it encloses. |

Over one iteration, a call's `−ΔΦ` and the change it makes to
`Φ(changed places)` cancel, so the goals over `accounts + measured −
entry` grow by the iteration's steps, its callees' bounds, and the
potential that the loop's own steps add. The invariant
`measured == Φ(changed places)` carries that sum across the havoc at the
head.

The invariant states, at every head, that the cost so far plus the
potential left is at most what entry paid, which is the `while` rule of
the quantitative Hoare logic (R1, R2). The prover's loop rule proves it
inductive, with the loop's written invariants as hypotheses (R6).
Charges are made once, at the call that incurs them, so an iteration is
never counted twice (R14, R15).

### Lambdas

A lambda is a region, checked as a function against each clause that
its function type states, since a callee relies on that clause. An
expected clause is checked as the plain clause of the same shape, which
implies it. A lambda whose function type and enclosing definition state
no clause is walked with no clause, so that its loops' clauses are
checked. A call in the definition's
recursion cycle inside a lambda is `CycleOfConstants`, since a callee
may multiply the lambda's time by a constant of its own. A lambda whose
function type states no clause on a resource that the enclosing
definition counts gets the default `cost R O(1)` under an enclosing `O`
clause, `cost R <= 0` under a `<=` clause, and `cost R == 0` under an
`==` clause. A callee's use of a
lambda's cost is charged the limit of the lambda's `<=` or `==` clause on
the resource, and otherwise the lambda's own constants, which are fixed
before the enclosing definition's (U6). A lambda's boundary is its
`mut` and `own` parameters and the captured variables that it modifies,
measured as a definition's are.

### Returns

At each `Jump(Return)` and at the end of the body, after exiting every
enclosing loop, for each clause of the definition:

1. For an amortized clause, add `Φ(boundary now) − Φ(boundary at entry)`
   to the accounts, with the returned value as the result.
2. Evaluate the budget: the clause's ghost function with the entry
   values of the parameters, the returned value as `result`, and the
   atoms.
3. Assert each goal of the clause, each with its own generated check. A
   goal's formula carries the clause's `when` condition, so the prover
   checks it in the runs where the condition holds. A callee's bound with
   a `when` condition is a candidate for a clause when the clause's own
   condition implies it.

### Recursion

The pass reads the definition's recursion cycle from the call edges,
extended with an edge from each definition to the owner of each monomial
of each potential it measures. A call of a member of the cycle is
charged, for each clause, the callee's `<=` and `==` bounds on the
resource when it states any, selected as any callee's: such a bound hides
no constant, and the induction proves it with the cycle's other clauses.
Otherwise the call is charged `CycleFactor` times the shape of the
callee's matching `O` clause at the call's arguments, minus `ΔΦ` for an
amortized one. A callee with neither is `CallHasNoBound`. A monomial
that names a constant of a member of the cycle is the check
`CycleOfConstants`, asserted where the charge is made; a potential
written in the constants of a function that raises it is such a cycle
(U3), and so is a bound that names its own function's time (D4).

### Types

For each type with a potential, the pass emits a ghost tree that the
prover proves once. Its parameter is a value of the type that meets the
type's invariants, and whose fields are each a valid value of their
type, a scalar within its range. It asserts:

| Goal | Check |
|---|---|
| Each coefficient of the type's whole potential, its own clause and its fields', is at least zero | `NegativePotential` |
| Each coefficient of the published bound is at least that coefficient of the whole potential (U9) | `PublishedBoundBelowPotential` |

The published bound reads the type's methods through their contracts,
which is a dependency on contracts, not on proofs, so it is no cycle
(R9).

### Expected costs

For each `cost expected R O(f)`, the pass asserts at entry, with the
check `ExpectedBoundAverages`:

```text
core.seed_total(fn(s) { h[core.seed() := s] }) <= f * core.seed_count()
```

where `h` is the growth of the definition's plain `O` bound on `R` with
the same `amortized`, preferring one that names `core.seed()`. The
prover encodes `core.seed_total` by linearity: it expands its body into
a sum of products and moves each factor that does not name the seed
outside the total. That is a fact about sums, which any specification
that uses `seed_total` gets.

## Generated checks

Each check is a `GhostAssert` whose reason names it, at the origin of
the construct that causes it. The prover assumes an assertion after it
checks it, so a check that fails with `false`, such as `CallHasNoBound`,
makes the rest of its path unreachable, and the goals on that path
report nothing more. The prover keeps that `false` in every later
query, as it keeps every fact that names no symbol.

A check at an origin is one claim, however many assertions state it: a
loop clause's goal is an invariant at the head and an assertion at each
`break` and `return` that leaves the loop, and when the clause fails, all
of them may. The prover's site for a check is the check at its origin,
without the moment at which an invariant is checked, so a failing check
is reported once, at its first failing assertion.

| Check | Where | Failure it prevents |
|---|---|---|
| `AllChargesFit` | A return, for an `O` clause | A bound that the function's cost exceeds |
| `NoConstantCharges`, `ExactChargesFit`, `ExactChargesEqual` | A return, for an exact clause | An exact bound that depends on a hidden constant, or that the cost exceeds |
| `LoopClauseHolds` | A loop head and each exit | A loop clause that the loop's cost exceeds |
| `DefaultLoopClauseHolds`, `DefaultLambdaClauseHolds` | The same, for a default clause | A loop or lambda that costs more than the default; the message asks for a clause |
| `LoopNeedsCostClause` | Before the loop | A loop whose cost no clause states |
| `CallHasNoBound` | The call | A call that the clause cannot count |
| `UnknownFunctionValue` | The call | A call of a function value whose cost nothing states |
| `UnboundedIntrinsic` | The operation | An intrinsic whose cost is unbounded |
| `UnknownBlockSize` | The allocation | A block counted by a `<=` or `==` bound on `allocated_bytes`, whose size is fixed only when the code is generated |
| `UntrackedCall` | The call | A `calls` count that misses calls |
| `UpperBoundOnly` | The call | An `==` bound that counts a callback whose type states only an upper bound |
| `WaitsForTasks` | The `concurrent` block or loop | A `time` bound over a wait for tasks, which may take any time |
| `CalleeCostUndefined` | The clause's use | `time(g)` for a callee whose bound mentions a parameter |
| `CycleOfConstants` | The charge | Constants that would have to be chosen before themselves |
| `NegativePotential`, `PublishedBoundBelowPotential` | The type | Credits created from nothing, and a bound that hides potential |
| `ExpectedBoundAverages` | Entry | An expected bound that the plain bound does not average to |
| `QuantifierCostVaries` | The quantifier | A quantifier whose elements cost differently, which `count` times one element's cost does not bound |

## Soundness

**Adequacy of the instrumentation.** For every region and every path
through it, the actual cost of the path on each resource is at most the
value of each clause's accounts at the end of the path, valued with the
real constants of the owners fixed earlier and with the real values of
the atoms. The proof is by induction on the path:

| Construct | Why the accounts stay an upper bound |
|---|---|
| Body entry, iteration start | `pay()` adds the step it pays for |
| An rvalue | The table adds at least its cost |
| A call with a selected bound | The callee's guarantee bounds its cost by the charge: `bound` for a plain bound, `bound − ΔΦ` for an amortized one, measured over the boundary that the callee's own goals used |
| A call in the cycle | The induction hypothesis, valued with `CycleFactor = C` |
| A call with no bound, an unknown function value, an unbounded intrinsic | The assertion fails wherever the call is reachable, so no proof exists |
| `Choose`, `Fork`, joins | The prover's rules for ghosts: each path keeps its own updates |
| A loop | The invariant bounds the cost so far by `E` less the potential left at the head; an exit's goals bound it by `E` less the refund, which is the loop's charge; the final test is charged to the enclosing region |
| Specification code | Erased at run time; it costs nothing |

**The goals.** At each return the goals imply the clause by "Why the
goals suffice". The prover's soundness is used as it is.

Potential is a function of values, never a record of where a value came
from. A value moved into a local, aliased by `match mut`, captured by a
lambda, passed `own`, copied, or constructed is measured where a
boundary receives it, whatever its path to that point (U4, U5, U6, U7,
U12, U14, U16, U17, R7, R16, R17). A view holds no potential, by the
table of potentials.

## Why each bug cannot occur

| Bug | Rule that rules it out |
|---|---|
| U1 | A clause that names `time(g)` charges the atom and still subtracts `ΔΦ` for an amortized selection |
| U3, D4 | `CycleOfConstants` over the call edges extended with potential edges |
| U4, U5, U6, U7, U12, U14, U16, U17 | Potential measured at boundaries, by one boundary function |
| U8, U15 | A `return` exits each enclosing loop, asserting its goals and charging its exit |
| A ghost statement reads a value not set where it runs | A statement's arguments are the values its term reads, and each site offers only values set where its statements go |
| A charge after a call reads an argument that the call changed or moved | The charge reads each argument through `Prior`, copied into a ghost before the call |
| A charge after a call reads a provider's potential from before the call | The providers are chosen again right after the call, before its charges |
| A loop measures a local that exists only in one iteration | A loop measures only the places it changes that are defined at its entry |
| U9 | The published bound is checked against the whole potential |
| U10 | `CalleeCostUndefined` where the instantiated bound mentions a parameter |
| U11 | Potential is readable by the predicate that checks field access |
| U13 | `pay()` at every body entry |
| U18 | A function value's or unknown provider's constant is an atom, which no constant absorbs |
| R1, R2, R6 | A loop is a region whose clause is the potential in its invariant |
| A loop's clause read where its inputs have no value | The clause is read on entry, at heads by the prover's loop rule, and at an exit only when it reads variables defined before the loop |
| R3 | Potential counts in `time` only |
| R4 | Intrinsics are charged by their contracts, and `storage_set_capacity` states an exact bound |
| R5, R10 | Least growth among the candidates of the first group; exact clauses select only exact bounds |
| R7, R16, R17 | Potential is a function of values |
| R8 | `time(g)` of an exactly bounded callee is its limit |
| R9 | The type's goals read contracts |
| R11 | Each clause selects its own charge |
| R12 | Decided: a `List` parameter's potential is hidden from other packages, and no published bound can cover a generic element's potential, so a plain bound over a `List` parameter from another package is not provable; such a function states an amortized bound. The bug hunt's test states the opposite and is replaced. |
| R13, R14, R15 | Charges are made once, where incurred; the `pending` account places the final test |
| D2 | `LoopNeedsCostClause` is asserted only for a loop with no clause |
| D3 | Every failure is a generated check at its cause, with no inferred notes |
| D5 | A derived method is charged by its fields |

Outside the pass:

| Bug | Fix |
|---|---|
| U2 | Inference: `mentions_parameter` includes value generics |
| X1 | Inference: `read_form_evidence` handles `Solution.BuiltIn` |
| A1 | Inference: a public clause's `time(T.method)` names a visible type |
| A2 | Inference: a published bound reads no field, through a pattern either |
| A3 | Inference: a potential names no trait method of a type parameter |
| D1 | Inference's message for `derives_inferred` on an internal opaque type |
| D6 | The stage1 parser spans the whole clause |
| T1 | The stale parser test |
| Multilinearity | Inference: a callee cost term occurs only as a factor of a summand of a bound or potential, at most once in each |
| `amortized` | Inference: `amortized` only on `time` |
| R19 | Solver limits, unchanged |

## What leaves the prover

The prover reads no `cost` clause, no loop `cost` clause, no potential,
and no `Specification.CalleeCost`; a `CalleeCost` that reaches it is a
compiler bug. One fact of the specification logic stays: a function type
or trait method that states `cost allocations == 0` returns, so a
specification may use its `ensures`, and the prover obliges that a
definition that may abort does not state it. The clause is proven by the
pass; the prover only relies on its meaning. Removed, in both compilers:

| Responsibility | Where it was |
|---|---|
| Counters, their state, and charges | `costs`, `counters`, `amounts`, `SymbolicState.spent`, the cost fields of `Query` |
| Potentials and spendable parameters | `potentials`, `list_lent_parameters`, the write-back's potential change |
| Loops, joins, forks, and lambdas of costs | `loop_costs`, the cost parts of `kernel`, `forks`, `lambdas`, `loops` |
| Promises, goals, expected costs | `cost_promises`, `check_expected_promise` |
| Callee cost terms | `compute_callee_cost`, `compute_method_cost`, `callee_cost_values`, `own_bound_atoms` |
| The cost algebra | the module or library `cost_bounds` inside the prover |
| Cost diagnostics | the prover catalog's cost obligations and notes |

## Where the pass runs

| Compiler | Pass | Position |
|---|---|---|
| stage1 | The module `mir.cost_bounds`, in the `mir` package, which depends on `type_checker` and `support` | The prover pass, after evaluation and before building the prover's context: it instruments the tree of each definition to be proven, and of each type's goals, and gives the prover the instrumented trees |
| stage0 | The library `stage0/cost_bounds`, depending on the MIR, types, interface, and catalog libraries | The database's proof lookups instrument the tree of the definition being proven when the prover reads it. The pass reads callees' contracts, types' clauses, and call edges through the same tracked lookups, so they become dependencies of the proof. |

The prover depends on neither. The pipeline depends on both.

## Language changes

| Rule | Before | Now |
|---|---|---|
| `time` | Each primitive operation and each call counts 1 | Each call and each loop iteration counts 1, and a linear intrinsic its length |
| `amortized` | On `time`, `allocations`, `allocated_bytes` | On `time` only |
| Potential | Counted in every metric | Counted in `time` only |
| What a plain caller of an amortized callee counts | The bound plus the entry potential of each lent parameter | The bound minus `ΔΦ` over the callee's boundary, which counts the entry potential of what the callee spends |
| A loop's `cost` clause | Bounds the loop's cost so far at each head; cannot be `amortized` | The potential of the loop's state: at each head, it bounds the cost of the rest of the loop plus the change in potential of the places it changes. The code around the loop pays its value on entry and gets back its value at the exit when it reads only variables defined before the loop. |
| A plain `time` bound | Covered the increase in potential of the definition's boundary | A worst case, saying nothing of potential |
| A loop with no `cost` clause | Inferred | Under a `<=` or `==` clause, any loop gets `<= 0` or `== 0`. Under an `O` clause, a `for` loop over a range or collection gets `O(count)`, and a loop with one integer `decreases` measure gets `O(measure)`, each times one plus the atoms its iterations charge; any other loop needs a clause |
| A lambda's cost | Inferred | The clauses of its function type, else `O(1)` or `== 0` |
| A call of a function value that is neither a parameter nor passed directly | Inferred where possible | Rejected |
| Several bounds of a callee | The least | The least growth at the arguments within the preferred group |
| `storage_set_capacity` | `cost time O(length)` | An exact bound |
| `time(f)` of a callee with only an exact bound | No value | Its limit |
| `time(T.method)` of a derived method or a scalar's method | Rejected as undefined | One step and its fields' times |
| Callee cost terms in a clause | Anywhere a polynomial allows | Only as factors of summands, once in each |
| `amortized` on a resource other than `time` | Allowed | Rejected (`types.amortized_other_resource`) |
| A bound that reads `result` and a `mut` parameter | Allowed | Rejected (`types.result_with_mut_parameter`): the call is charged after it returns |
| An expected bound without a plain `O` bound of the same kind | Allowed | Rejected (`types.expected_without_plain_bound`) |
| A potential that names a type parameter's method | Rejected as an undefined callee cost | Rejected (`types.bound_method_in_potential`), since each caller chooses the method's constants |
| A callee cost term that reaches itself through other terms | Unbounded recursion | No value |
| Widening a function value to a type with cost clauses | Rejected by inference, which requires the value's clauses to imply the type's, and checked again by the prover | Rejected by inference only; a lambda is checked against the type it is passed as |

## Tests

Each test states one claim of this document, in both compilers.

| Level | Example claims |
|---|---|
| The pass, one rule | "a call of an `O(n)` callee adds `max(n, 0)` to its `Factor` account and 1 to its `Offset` account before the call"; "a `while` condition's charges reach the enclosing region when the condition fails"; "a `return` inside a loop asserts the loop's goals" |
| Selection | "an exact clause selects the callee's `<=` bound over its `O` bound"; "a plain clause selects the least growth among the callee's plain bounds" |
| Potential | "an amortized call subtracts the change in its `mut` argument's potential"; "a view's potential is zero" |
| Programs | The bug hunt's tests, each stating what this design requires, with R12's replaced |

Printing an instrumented tree shows what cost checking asks the prover
to prove, which is the first step in reading a failure.
