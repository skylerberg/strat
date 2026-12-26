# Compiler dependencies

Each compiler pass defines its input relations. An entry identifies the
definition that consumes an input, the input role and the target definition.
The database of a workspace holds one version of each package, so the key of a
definition identifies it.

The [database](database/tables.strat) stores one edge for each definition and
each definition that it uses, with the set of `Kind`s of the use:

| Table | Key | Value |
|---|---|---|
| `dependencies` | source | each target, with the kinds of its edge |
| `dependents` | target, source | the kinds of the edge |

Loading reads the targets of a source, and invalidation reads the sources of a
target. `graph.write_dependencies` writes both tables in one transaction. An
edge names definitions by `StableKey`. The Core of a definition holds its
`DefinitionId`.

The write types in [the root of the database](database/root.strat) restrict
which relations each producer can publish. The binary codec encodes values.
Changing the order of fields or adding a source location to a payload
cannot introduce a dependency.

## Producers

The last column is the kind of the stored edge, if the database stores one.

| Producer | Published relation | Meaning | Kind |
|---|---|---|---|
| Resolution | Header bindings | A name in the signature resolves to this target. A generic parameter refers to its owner. | |
| Resolution | Body bindings | Only the body needs this binding. A binding in both sets belongs to the header. | |
| Declaration checking | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. | `Signature` |
| Declaration checking | Operations | A capability has this operation. The operation's Core adds the edge to its capability. | `Member` |
| Inference | References | The typed definition and its evidence refer to these declarations. | `Signature`, `Body` |
| Inference | Body lookups | A `provide` expression depends on each selected implementation. Monitor checks depend on the capability and its methods. | `Body` |
| Evaluation | Evaluated calls and pattern constants | Evaluation or exhaustiveness checking used these definitions. | `Evaluation` |
| Proof analysis | References | These direct graph edges support recursion, evaluation and cost analysis. | `Reference` |
| Proof | Contracts | The proof relies on these specifications. | `ProofContract` |
| Proof | Bodies | The proof needs bodies such as constants, recursive peers and method bodies. | `ProofBody` |
| Proof | Evaluation roots | A change to a reachable executable body can change an evaluated result. | `ProofEvaluation` |
| Proof | Cost roots | A change to a reachable cost input can change the bound. | `ProofCost` |

The pipeline computes bindings from resolved targets and source positions.
The database stores the binding edges. Resolved names, brackets and holes
exist only during frontend checking.
The type walk visits bounds and capability conditions as well as
ordinary type arguments. The body walk follows calls, evidence,
substitutions, patterns and places. The frontend publishes the resulting
references with the checked definitions.
The evaluator receives the pattern constants from the same walk.
Code generation publishes no dependency. A development build stores the
machine code of each function beside the digest of its lowered body, and a
later build uses the code only if it lowers the function to the same digest.
A routine of the runtime belongs to the standard function that initializes the
hash seed or, in a test program, to the one that runs the tests.

The C files of a package are part of its source hash. After the check, the
foreign pass compiles the C of each module and records a digest of the
preprocessed text for each foreign declaration, in each profile. A changed
digest clears the stored results of the tests that reach the declaration
through body references, evaluations, and interfaces.

## Core

The [Core program](core/root.strat) has a map per definition kind.
The database indexes declarations by stable key. Resolution uses the
source kind and owner to distinguish ordinary methods, capability
operations, implementation methods and helpers. Changes to membership
can alter that classification without changing the key.

The [loading design](DEPENDENCY_LOADING.md) selects complete definitions.
Reading a function's signature leaves references used only by its body
outside the caller's required inputs. The database can track changes to
public facts separately from body changes without storing another copy
of the signature.

The checker resolves each member to its owner and each implementation
method to its capability method. The implementing type and capability
determine the implementation's definition ID. The database and
code generator use this ID directly.

Each method retains its effective signature and the substitution for
its inherited contract. Specialization projects output arguments from
that substitution. The prover uses the same projection for size change
analysis. The checker discards its lookup scopes and grant decisions
before lowering.

## Propagation

The frontend resolves and checks the pending definitions together.
A signature fingerprint covers type facts, bounds, effective method
signatures and lookup keys. Changes to these facts can invalidate a
caller with unchanged source. When rechecking it, recover its syntax
and repeat resolution. A failure invalidates its previous success.
Lookup facts can invalidate a previous rejection when the missing
declaration appears.

The database keeps the previous Core of a pending definition. `write_core`
compares it with the new Core, and discards results in the transaction that
stores the new Core:

- A definition whose Core is identical keeps its results, such as after an edit
  that only changes the layout of its source.
- A definition whose Core changed starts one walk over the stored edges. The
  walk follows a changed interface through signatures, and a changed body
  through calls, evaluations and proofs. A definition that the walk reaches
  loses its ownership facts, evaluations and proof.

| Change | Edges that the walk follows |
|---|---|
| Interface | `Signature` transitively, then `Signature`, `Body` and `ProofContract`, then `Evaluation` transitively |
| Interface | `Reference` transitively, then `ProofCost` |
| Core | `ProofBody` |
| Core | `Evaluation` transitively |
| Core | `Reference` transitively, then `ProofEvaluation` |
| Core | `Signature`, `Body` and `Evaluation` transitively, for the results of tests |
| Core | `Signature` and `Body` transitively, for the sink check of `main` |

The interface of a function includes its contract. The interface of every other
definition is its whole Core, so the interface of a transparent proof function
includes its body. The cost of a call depends on the callee's contract, so a
changed body keeps the cost proofs of its callers. The deletion of a definition
starts the same walk before its edges are deleted.

A result that exists is current, unless its definition waits for a new Core.
Later passes compute the results that are missing and invalidate nothing. The
exception is the C code of a foreign declaration, which is not part of Core.

A stored edge describes the inputs of the stored result. The walk therefore
follows the edges from before the change. Two rules read the
new edges. The first concerns recursion: a changed body can close a recursion through functions that did not
change, whose proofs assumed that they do not recurse. After `write_core`
stores the new edges, it discards the proof of each function that reaches a
replaced definition and that the definition reaches, by `Signature`, `Body` and
`Reference` edges. A new definition starts no such walk, because a stored proof
can reach it only through a replaced one.

The second concerns the sink check of `main`, which depends on every body that
`main` reaches. The declaration of an entry point records whether its sink check
is pending, passed, or unneeded because `main` provides no sink. After
`write_core` stores the new edges, a passed check becomes pending if `main`
reaches a changed definition. `main` keeps its ownership facts, evaluations and
proof, which do not depend on those bodies. A rejected check stays pending.

The sink check reads the stored edges to select the Core that it loads. A
definition emits to a sink only if it reaches a definition with a `Body` edge to
the sink, because an implementing method names its capability in its signature.
The check loads the whole program only if a provider carries a function, `main`
may call itself, or a function may provide `tasks.Run` beside a sink that
changes its provider. The database stores no edge from a definition to itself,
so the check reads the Core of `main` for a direct call of `main`.

## Boundaries

Each pass specifies which inputs it needs to read. Reverse
invalidation uses the previous program's relations. An evaluation can
require both branches to be available even though only one branch ran.
A new call requires its current callee even when the previous definition
had no such edge.

The compiler lowers Core to MIR for ownership, evaluation, proofs and code
generation. Proof preparation and executable body loading still expand
frontiers with database access. Each pass publishes its results in one
transaction.
