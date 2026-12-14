# Ghost state in the prover

This document describes ghost state: ghosts with initial values, ghost
assignments, ghost choices, generated assertions, generated loop
invariants, and ghost functions. A pass that runs after type checking
supplies them for one definition, the prover verifies them, and no other
stage sees them.

The first producer is cost instrumentation, designed in
`stage1/COST_INSTRUMENTATION.md` on the branch `potential-ownership`.
Ghost state adds no source syntax.

## Where ghost state lives

The prover verifies `type_checker.core` directly. Ghost state is not part
of `core`: a definition's ghost state is a `GhostProgram`, defined in
`prover/lowering/ghost.strat`. A producer passes a map from definitions to
their programs to the prover pass, as `ghost_programs` of
`pipeline.prove_prepared`, which hands it to `lowering.build_program_model`.
Code generation,
the ownership check, MIR, and the evaluator never see a ghost, so none of
them needs a case to erase one.

```text
public type GhostProgram(
  ghosts: List[GhostDeclaration] = [],
  ghost_functions: List[GhostFunction] = [],
  at_body_start: List[GhostAction] = [],
  at_body_end: List[GhostAction] = [],
  before_statement: Map[UInt64, List[GhostAction]] = [:],
  after_statement: Map[UInt64, List[GhostAction]] = [:],
  at_then_end: Map[UInt64, List[GhostAction]] = [:],
  at_else_end: Map[UInt64, List[GhostAction]] = [:],
  at_loop_end: Map[UInt64, List[GhostAction]] = [:],
  loop_invariants: Map[UInt64, List[GhostInvariant]] = [:],
)
```

| Field | Where the prover runs it |
|---|---|
| `at_body_start` | Before the body's first statement |
| `at_body_end` | After the body's value, before the return obligations |
| `before_statement`, `after_statement` | Around the `core.Statement` with that id. A branch of `Concurrent` is a statement, so its actions end that branch. |
| `at_then_end`, `at_else_end` | At the end of a branch of the `If` expression with that id |
| `at_loop_end` | At the end of each iteration of the `While` or `For` statement with that id |
| `loop_invariants` | With the written invariants of the loop with that id |

## Actions and expressions

```text
public type GhostAction =
  | Assign(ghost: UInt64, value: GhostFormula)
  | Choose(ghost: UInt64, condition: GhostFormula, witness: GhostFormula, reason: GhostReason)
  | Assert(condition: GhostFormula, reason: GhostReason)
```

A `GhostFormula` holds a `GhostExpr`: a ghost read, a ghost function's
call, the result, a source local, a literal, an operator, or `Core`, which
embeds a `core.Expression` of the definition. A ghost's only name is its
index in `ghosts`, and each starts with its declared initial value on
entry to the definition.

| Mistake | Why it cannot be written |
|---|---|
| Ghost code that writes a local of the program | An action names only a ghost index |
| Code that runs and reads a ghost | A ghost appears only in a `GhostExpr`, and no `core` expression holds one |
| A read of a ghost that nothing assigned | Each ghost starts with its declared initial value |
| One ghost under two names | A ghost has one name, its index |

A ghost may hold a specification-only type, such as `Integer`, whose
arithmetic is unbounded.

`Choose` obliges the condition with the witness in the ghost's place, then
gives the ghost a fresh value and assumes the condition of it. The witness
makes the assumption safe: a condition that no value meets is a failed
obligation, not a contradiction in the facts.

## Loop invariants

A written invariant is a `core.LoopClause` of the loop. A generated one is
a `GhostInvariant(clause, reason)` in `loop_invariants`. The prover joins
both into one list of `LoopInvariant`, obliges each on entry and at the
end of every iteration, and assumes each at the head. A ghost that an
action in the loop's body assigns is a changed part of the loop, so the
prover havocs it at the head.

## Ghost functions

```text
public type GhostDefinition =
  | Defined(body: GhostFormula)
  | Abstract(postconditions: List[GhostFormula], witness: GhostFormula, reason: GhostReason)

public type GhostFunction(
  parameters: List[types.Type],
  result_type: types.Type,
  definition: GhostDefinition,
)
```

A ghost function's formulas take its arguments as `parameters: List[core.Local]`,
by position. A function calls only functions declared before it, so the
definitions are well-founded.

| Definition | The prover |
|---|---|
| `Defined(body)` | Defines one function symbol, with the body as its definition |
| `Abstract(postconditions, witness, reason)` | Declares one function symbol and assumes its postconditions of every call, after obliging them of the witness for fresh arguments |

A function's symbol is the same at every call in the definition, so equal
arguments give equal results, and `f(v) - f(v)` is zero.

## Forks

The prover composes a fork's branches in order, so ghost updates in two
branches compose: two branches that each add one to a ghost add two. When
a branch leaves the fork early, a ghost that another branch may change is
forgotten, which loses precision and never proves something false.

## Reasons

```text
public type GhostReason =
  | Written
  | Generated(origin: core.Origin, check: diagnostics.GeneratedCheck)
```

A written assertion keeps its description, which quotes its source. A
generated check names the construct it checks by `origin`, and its
description by `check`.

## Tests

There is no producer yet, so the probes in `probes/ghost.tests.strat`
build a `GhostProgram` from the checked core body, keyed by the ids of its
statements and expressions, and pass it to `pipeline.prove_prepared`.

## Decisions

| Question | Decision |
|---|---|
| Why ghost state is not part of `core` | `core` is shared by the type checker, MIR, and the prover. A ghost case in it would be a case for every other consumer to erase. |
| A generated check in a `test` | Obliged. A written assertion in a test is assumed, since running the test checks it; running checks nothing that a pass generated. |
| The field that holds an abstract function's `ensures` | `postconditions`, since `ensures` is a keyword of Strat |

Open, for a later change: a chosen value is assumed in its type's range
only, and an abstract function's result is not assumed valid. Each is a
missing assumption, which can fail a proof but never proves something
false.
