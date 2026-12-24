# Compiler dependencies

Each compiler pass defines its input relations. A row identifies the
package and definition that consume an input, the input role and the
target definition or lookup key. The database resolves package versions
through the active package graph.

Each declaration references its set of inputs in `dependency_edge`.
A package fork shares each set until either declaration changes its inputs.
The `declaration_dependency` view looks up inputs by consumer. The
`reverse_dependency` view looks up consumers by target and restricts
them to the selected packages.

Only the database assigns integer tags.
The write types in [store.strat](database/store.strat) restrict which
relations each producer can publish. The binary codec encodes values.
Changing the order of fields or adding a source location to a payload
cannot introduce a dependency.

## Producers

| Producer | Published relation | Meaning |
|---|---|---|
| Resolution | Header bindings | A name in the signature resolves to this target. A generic parameter refers to its owner. |
| Resolution | Body bindings | Only the body needs this binding. A binding in both sets belongs to the header. |
| Declaration checking | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. |
| Inference | References | The typed definition and its evidence refer to these declarations. |
| Inference | Body lookups | A `provide` expression depends on each selected implementation. Monitor checks depend on the capability and its methods. |
| Evaluation | Evaluated calls and pattern constants | Evaluation or exhaustiveness checking used these definitions. |
| Proof analysis | References and non-aborting calls | These direct graph edges support recursion, evaluation, cost and abort analysis. |
| Proof | Contracts | The proof relies on these specifications. |
| Proof | Bodies | The proof needs bodies such as constants, recursive peers and method bodies. |
| Proof | Evaluation roots | A change to a reachable executable body can change an evaluated result. |
| Proof | Cost roots | A change to a reachable cost input can change the bound. |
| Proof | Non-aborting roots | A change to reachable run sites can invalidate a non-abortion assumption. |
| Code generation | Item metadata | A fragment depends on its layouts, instantiations, links, source sites, the types of its owner and the definitions that its expansion read. |

The pipeline computes bindings from resolved targets and source positions.
The database stores the binding edges. Resolved names, brackets and holes
exist only during frontend checking.
The type walk visits bounds and capability conditions as well as
ordinary type arguments. The body walk follows calls, evidence,
substitutions, patterns and places. The frontend publishes the resulting
references with the checked definitions.
The evaluator receives the pattern constants from the same walk.
Code generation supplies the inputs of each emitted fragment separately.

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

The database stores Core bodies,
typed contracts and ownership facts even when a check skips proofs. It compares
the body and ownership facts independently of the contract. The contract
includes the defining equation of a transparent proof function. Proofs
that rely on a specification wait for its typed contract. A contract edit
invalidates those proofs without scheduling inference in callers. Proofs
that rely on a whole definition depend on both its contract and its body.

The reverse reference closure carries body and cost changes separately. A function with a declared
allocation bound can return a different integer without affecting the cost
of a call. A changed contract or changed run sites can affect that cost.
The prover can infer allocations from implementations of `Default`,
`Equal`, `Hash` and `Ordered`. A changed implementation body therefore
affects those costs even when the signature stays equal. Missing run
information requires conservative invalidation. Evaluation still depends
on the executable body in all these cases.

A change can affect several paths through a recursive group. The recursive
query visits each package and definition at most once per change kind
(body, cost, or both). The database groups consumers by declaration.
Only body changes invalidate lowered artifacts, including when a proof
also depends on a changed contract.

## Changed definitions

A backend that keeps a compiled program asks the database for the changes since
its last build. `advance_code_baseline` returns the changed definitions, the
changed interfaces, the relocated definitions and a new baseline. A baseline holds the revision of the
database and the package rows that the build used. Each program has its own
baseline, so a check between two builds hides no change.

Triggers in the [schema](database/schema.strat) stamp a definition with the next
revision, whichever statement writes it. They cover every way in which its code
can change:

- An edit or a changed input marks its analysis stale.
- A write replaces its Core or analysis result.
- A changed body discards the lowered items that depend on it. The statement
  marks the definition, and a trigger discards the items.

The third case makes the changed definitions a superset of those whose lowered
items the database discards. A definition can be stamped although its result
stays equal, and a consumer compares its own inputs.

A write that replaces the interface hash of a definition also stamps its
interface. The hash covers the signature or the fields, and the derived type
facts. The users of a changed interface are themselves changed definitions. An
instance of a generic function can also read the interface of a type argument,
which no edge of the function names, so a backend selects such instances by the
changed interfaces.

An edited file relocates each of its definitions. The deletion of a definition
leaves a record with its revision. When a package uses another row than the
baseline, the query compares the results of the two rows and adds the
definitions whose execution depends on a difference. The changes are unknown
once the row of the baseline is pruned.

## Boundaries

Each pass specifies which inputs it needs to read. Reverse
invalidation uses the previous program's relations. An evaluation can
require both branches to be available even though only one branch ran.
A new call requires its current callee even when the previous definition
had no such edge.

The compiler lowers Core to MIR for ownership, evaluation, proofs and code
generation. Run sites approximate changes to call topology.
Proof preparation and executable body loading still expand
frontiers with database access. Package linking still issues queries per
package. Local SQL cost bounds therefore do not establish a bound for a
whole command. Publication currently uses individual batch transactions.
