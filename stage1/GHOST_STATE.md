# Ghost state in MIR

This document designs ghost state for MIR: ghost locals, ghost
assignments, ghost choices, ghost loop invariants, and ghost functions.
A pass that runs after MIR is lowered and its ownership is checked
inserts them. The prover verifies them as it verifies any code, and
every other consumer of MIR erases them.

The first producer is cost instrumentation, designed in
`stage1/COST_INSTRUMENTATION.md` on the branch `potential-ownership`.
This change does not depend on it. It adds no source syntax: the MIR's
shapes are chosen so that a later `ghost var` in source can lower to
them.

## What MIR has

| Construct | Meaning | Handled by |
|---|---|---|
| `Basic.GhostAssert(condition, is_by_bit_vector)` | An assertion that the prover checks | The prover's `reader.truss`; code generation drops it in `codegen/lowering/mir_form.truss` |
| `Basic.Proof(code: Tree)` | A proof block: a ghost tree that reads the body's locals | The prover's `run_ghost_code` |
| `Basic.EvaluatedAssert(code: Tree)` | An assertion decided by evaluation | The prover |
| `Rvalue.Specification(...)` | Entry values, results, specification functions, quantifiers | The prover |
| `LoopClause.Invariant(clause: Formula)` | A written loop invariant | The prover's `loops.truss` |

What is missing is state. A proof block's locals end with the block, and
a formula reads only source locals. So ghost code cannot carry a value
from one point of a body to a later one, and a later pass cannot ask the
prover to check anything that it did not write in source.

## Additions

Names are stage1's; stage0 uses the same names in OCaml's case.

| Addition | Purpose |
|---|---|
| `LocalKind.Ghost(ghost: UInt64)` | A ghost local of a body. A formula reads it through a parameter of the same kind. |
| `Basic.GhostAssign(ghost, value: Formula)` | Sets a ghost local to a formula's value |
| `Basic.GhostChoose(ghost, condition: Formula, witness: Formula, reason)` | Sets a ghost local to some value that meets the condition, after proving that the witness meets it |
| `LoopClause.GhostInvariant(clause: Formula, reason)` | A loop invariant that a pass generated |
| `GhostAssert` gains `reason` | Says why a generated assertion exists |
| `Tree.ghost_functions: List[GhostFunction]` | Ghost functions of a tree: defined, or abstract with a contract and a witness |
| `Specification.GhostCall(function: UInt64, arguments: List[Operand])` | A call of a ghost function in a formula |
| `GhostReason`, with the catalog of generated checks | The description, code, and position of a failed generated check |

### Locals

```truss
public type LocalKind =
  | Source(local: core.Local, mode: language.Mode, is_var: Bool, is_binding: Bool)
  | Temporary
  | Lent(mode: language.Mode)
  | Ghost(ghost: UInt64)
  | GhostParameter(position: UInt64)
  derives Equal, Hash
```

A body declares each ghost local in its `locals`, with its type. A ghost
local may hold a specification-only type, such as `Integer`, whose
arithmetic is unbounded and so needs no overflow obligation, or
`Sequence`; runtime code cannot hold these types, and the lint keeps it
from reading the ghost. A formula's parameter of kind `Ghost(ghost)`
reads the body's ghost local with that number, as a parameter of kind
`Source(local)` reads a source local. `GhostParameter(position)` is a
ghost function's parameter.

### Statements

```truss
public type Basic =
  | Assign(target: Place, value: Rvalue)
  | Call(destination: Option[Place], call: Call)
  | Lend(part: UInt64, call: Call)
  | Live(locals: List[UInt64])
  | Dead(locals: List[UInt64])
  | Assert(condition: Operand)
  | Echo(value: Operand)
  | LoanStart(
    loan: UInt64,
    borrowed: Operand,
    mode: language.Mode,
    duration: LoanDuration,
  )
  | LoanEnd(loans: List[UInt64])
  | GhostAssert(condition: Formula, is_by_bit_vector: Bool, reason: GhostReason)
  | GhostAssign(ghost: UInt64, value: Formula)
  | GhostChoose(ghost: UInt64, condition: Formula, witness: Formula, reason: GhostReason)
  | Proof(code: Tree)
  | EvaluatedAssert(code: Tree)
```

`GhostChoose`'s condition reads the ghost local's new value through its
`Ghost(ghost)` parameter. The prover obliges the condition with the
witness in its place, then gives the ghost local a fresh value and
assumes the condition of it. The witness makes the assumption safe: a
condition that no value meets is a failed obligation, not a
contradiction in the facts. A pass uses a choice where a value is known
only by bounds, such as "an amount between zero and a limit".

### Loop invariants

```truss
public type LoopClause =
  | Invariant(clause: Formula)
  | GhostInvariant(clause: Formula, reason: GhostReason)
  | Decreases(measures: List[Formula])
  | Cost(clause: Cost)
```

The prover treats a ghost invariant as it treats a written one: it is
obliged on entry and at the end of every iteration, and assumed at the
head. A ghost local that the loop's body assigns is a changed part of
the loop, so the prover havocs it at the head.

### Ghost functions

```truss
public type GhostDefinition =
  | Defined(body: Formula)
  | Abstract(ensures: List[Formula], witness: Formula, reason: GhostReason)

public type GhostFunction(
  parameters: List[types.Type],
  result_type: types.Type,
  definition: GhostDefinition,
)

public type Tree(body: Body, lambdas: List[Body], ghost_functions: List[GhostFunction])
```

A `GhostCall` names a function of the tree that holds the formula by its
index.

| Definition | The prover |
|---|---|
| `Defined(body)` | Defines one function symbol for the tree, with the body as its definition |
| `Abstract(ensures, witness, reason)` | Declares one function symbol for the tree and assumes its `ensures` of every call. Before the first use, it obliges the `ensures` of the witness for fresh arguments, so the assumptions have a model. |

A function's symbol is the same at every call in the tree, so equal
arguments give equal results, and `f(v) - f(v)` is zero. A ghost
function may not call itself, directly or through another; recursion,
which a potential over a recursive type needs, is later work.

### Reasons

```truss
public type GhostReason =
  | Written
  | Generated(origin: core.Origin, check: catalog_ghost.GeneratedCheck)
```

A written assertion keeps today's description, which quotes its source.
A generated check names the construct it checks by `origin`, and its
description by `check`. The catalog of generated checks is a new module
of the MIR package in stage1, `mir/catalog_ghost`, and a new interface of
the catalog library in stage0, `diagnostics/catalog/ghost.mli`, which
MIR may depend on since the catalog depends on nothing of MIR. This
change adds one check, `Assertion`: "This generated assertion may not
hold." A producer adds its own checks, each with its code and message.
The prover passes a check to the catalog and never branches on it.

## The prover

| Construct | The prover |
|---|---|
| A ghost local | A local of the symbolic state under the new key `LocalKey.Ghost(ghost)`. Joins merge it; loops havoc it when their body assigns it. |
| `GhostAssign` | Evaluates the formula and binds the result |
| `GhostChoose` | Obliges the condition of the witness, then binds a fresh value and assumes the condition of it |
| `GhostAssert` | As today, with the reason's description |
| `GhostInvariant` | As a written invariant, with the reason's description |
| `GhostCall` | Applies the function's symbol to the evaluated arguments |
| A ghost function | Its symbol and definition, or its symbol, assumed `ensures`, and witness obligation |

Nothing else changes. In particular, the prover learns no meaning of any
ghost local.

## Other consumers of MIR

Ghost code is inserted after the ownership check, so ownership never
sees it. Every other consumer must leave it alone. The files that match
`GhostAssert` today are the ones to update:

| Consumer | stage1 | stage0 | Treatment |
|---|---|---|---|
| Code generation | `codegen/lowering/mir_form.truss`, `codegen/lowering/constants.truss` | `codegen/lowering/lower/mir_form.ml`, `codegen/lowering/lower/constants.ml` | Erase ghost statements and invariants, and allocate no ghost local |
| MIR walks | `mir/mir/walk.truss` | `mir/mir/walk.ml` | Visit formulas in ghost statements; report a ghost assignment as a change, so loops havoc it |
| Moves | `mir/moves/moves.truss` | `mir/moves/moves.ml` | No move or borrow |
| Call edges | none today | `mir/call_edges/call_edges.ml` | A `GhostCall` is no edge. A call in a ghost formula is a dependency on the callee's contract, as a call in a specification is. |
| Lent roots | none today | `mir/mir/lent_roots.ml` | No root |
| Ownership actions | `ownership/ownership/actions.truss` | `ownership/ownership/actions.ml` | No action; also never reached, since ghost code comes after the check |
| Termination | `prover/size_change/summarize.truss` | `prover/size_change/size_change.ml` | A `GhostCall` is no call |
| The MIR builder | `mir/mir_builder/builder.truss` | `mir/mir_builder/builder.ml` | Builds `GhostAssert` with `Written`; builds no other ghost state |
| The MIR lint in tests | none | `test/mir_lint/mir_lint.ml` | Runs the ghost lint below |

## The ghost lint

A pass that inserts ghost code can make three mistakes the prover cannot
see: ghost code that changes the program, a ghost read before any
write, and a ghost function that recurses. A lint over MIR rejects them,
in `mir/mir` in both compilers, and the tests run it on every body they
build.

| Rule | Prevents |
|---|---|
| A ghost statement writes only ghost locals | Ghost code changing what the program computes |
| No real statement, operand, or branch condition reads a ghost local | The same, through a value |
| Every path assigns a ghost local before a formula reads it | A read of an unassigned ghost |
| At most one branch of a concurrent fork assigns a given ghost local | A data race in ghost code, which the prover's join of concurrent branches does not model |
| No ghost function calls itself, directly or through another | An unsound definition |

## Tests

There is no producer yet, so tests insert ghost code themselves. stage0
adds a hook, `Database.For_testing.prove_rewritten`, that applies a
test's rewrite to a definition's MIR before the prover reads it, and a
small builder of ghost statements and formulas for the tests. Each test
states one claim:

| Test | Claim |
|---|---|
| A ghost local assigned before an `if` and again in one branch | After the join it is the branch's value under the branch's condition |
| A ghost counter in a loop with the invariant `counter == index` | Proven; with `counter == index + 1`, the invariant fails on entry with the generated description |
| `GhostChoose` with a witness that meets the condition | Afterwards the condition holds of the ghost, and its equality with the witness does not |
| `GhostChoose` with a witness that fails the condition | One failed obligation, at the choice |
| A defined ghost function `square` | `square(3) == 9` is proven |
| An abstract ghost function with `ensures result >= 0` | `f(v) - f(v) == 0` and `f(v) >= 0` are proven; `f(v) == 0` is not |
| An abstract ghost function whose witness fails its `ensures` | One failed obligation for the witness |
| A generated assertion that fails | The diagnostic has the check's code and message, at the check's origin |
| A program with ghost code inserted | Generates the same C as without it |
| The lint | Rejects each mistake in its table, one test each |

In stage1, the lint and the walks are tested in the MIR package with MIR
built in the test, and the prover's handling as probes, which are
type-checked here and not run.

## Decided while building stage0

| Question | Decision |
|---|---|
| What `GhostAssign` and `GhostChoose` name | The body's MIR local, as `Lend.part` and `Dead` do. The local's kind, `Ghost(ghost)`, carries the number that a formula's parameter of the same kind reads. |
| When an abstract function's witness is obliged | When the prover enters the tree, before any use: in the function's own proof, a lambda's body, a proof block, a law proof, and a body whose cost is read |
| A ghost function whose definition or `ensures` reads a value that its parameters do not determine | Unsupported, as the construct `GhostFunctionDefinition`, since it cannot be one symbol for the tree |
| What a failed generated invariant says | The check's message, plus the moment, as a written invariant's message has: "It is a loop invariant, which must hold on entry to the loop." |
| What a failed written choice or abstract witness says | `AssertionMayFail`, quoting the condition or the witness. No source produces either yet. |
| A generated check in a `test` | Assumed, as a written assertion in a test is |
| A written invariant | Checked by the same code as a ghost invariant, with the reason `Written` |
| Where the lint lives in stage0 | `test/mir_lint`, since only tests run it there and a module of `mir` exported only for tests is forbidden. In stage1 it stays in `mir/mir`. |
| A second test hook | `Database.For_testing.render_rewritten`, for the test that ghost code generates the same C |

Open, for a later change:
- **Which races the lint rejects.** It rejects two `concurrent` branches that assign one ghost local. It does not yet decide whether a `parallel` fork, a branch that reads a ghost that another branch assigns, or a ghost assigned in a `parallel for` or `concurrent for` body is a race.
- **Definite assignment.** The lint's check is conservative: an assignment inside a loop's body, a fork's branch, or the right side of a short-circuit operator does not count after it.
- **Assumptions about chosen values.** A chosen value is assumed in its type's range only, and an abstract function's result is not assumed valid. Each is a missing assumption, which can fail a proof but never proves something false.

## Decided while building stage1

The decisions above hold in stage1, with these differences:

| Question | Decision |
|---|---|
| The field that holds an abstract function's `ensures` | `postconditions`, since `ensures` is a keyword of Truss. `Contract` names its own field the same way. |
| Where a generated check's code and message are | In `mir/catalog_ghost`, as `find_code` and `describe`. The prover's catalog calls both and does not match on the check. |
| The hook that rewrites a definition's MIR in tests | No hook in the pipeline. `lower_and_check_ownership` returns the MIR table as a value, so a probe replaces the definition's body part with `mir_builder.build_code` of the rewritten tree before `pipeline.prove`, where a producer will. |
| Where the prover enters a tree | `run_tree` in `prover/core/lambdas.truss`, which `run_code`, a proof block, and a body whose cost is read share. The function's own proof enters its tree in `translate.truss`. |
| How a check chooses between its written and its generated obligation | `locate_ghost_check` in `prover/core/obligations.truss`. An assertion, a choice, a witness, and a loop invariant share it. |
| Call edges and lent roots | Unchanged. `mir/call_edges` reaches ghost formulas through `iter_code`, and `find_callee` finds no callee in a ghost statement. `mir/lent_roots` matches no ghost statement. |

## Order of work

Build it in stage0 first, then port it to stage1 from this document, not
from stage0's code:

1. stage0's tests run here, and nearly all of this change is
   integration: the prover's handling and every consumer's erasure. Only
   a whole-program test shows that a ghost local joins, loops, and erases
   correctly. stage1's whole-program tests are probes, which are not run
   here.
2. stage0's database stores MIR as a blob of the contract and body
   facts, so new MIR constructs need no change to its schema, and this
   change adds no fact. The database does not shape this design.
3. Porting from this document, not from the OCaml, keeps stage0's shape
   out of stage1.
