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
| Interfaces | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. |
| Inference | Names | What the typed definition names, with its type arguments. See [Names](#names). |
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
substitutions, patterns and places. Inference supplies the resulting
references to the scheduler and passes them to lowering for publication.
The evaluator receives the pattern constants from the same walk.
Code generation supplies the inputs of each emitted fragment separately.

## Names

`list_names` in [definition_names](core/definition_names/definition_names.strat)
lists what a checked definition names, written over its own type parameters:

| Kind | Holds |
|---|---|
| Call | The function and its arguments |
| Function value | The function, its arguments and its type as a value |
| Constant | The constant |
| Operation | The comparison, hash, encoding or copy, and its operand type |
| Provide | The implementation, its capability, its arguments, and whether tasks share it under a lock |
| Capability method | The capability and the slot of the method that a call reaches through it |
| Foreign | The operation of the C library or another native library |
| Invariant | The type whose invariant a reflected construction checks |
| Type | A declared type of a local or an expression |
| Mention | A declaration that the typed definition does not show, such as the declaration of a capability method |

A copy holds the type of its result, so a copy of a view that owns its result
holds the viewed type. A literal that becomes an owned value and an array filled
with one value are copies as well. A literal that is only read is a place in
static data and names no copy. A pattern that is equal to a constant is a
comparison of its type.

A name belongs to the compiled code or only to contracts and proofs. A name
inside a `provide` holds the capabilities that it provides, and a name inside a
lambda holds the capabilities of the lambda's type, which hide those around it.
They decide which conditional capabilities a call passes. A name inside a
`reflect` holds the arms and the field loops around it. An arm binds
the parts of the type as type parameters, and a loop over fields binds the type
of the field as one, so the arguments of a name refer to them. The shape of a
concrete type then selects the names without a look at the body.

The database stores each name as an edge with a detail. An operation on a type
parameter and a foreign operation have no declaration of their own, so their
target is the definition itself. `reverse_dependency` leaves out the names of a
definition for itself.

## Core

The [Core package](core/strat.toml) defines declaration identities, types,
checked definitions and their traversals. It depends on the standard library
catalog and compiler support. The checker owns name resolution, visibility,
grants, bound solving and exhaustiveness checking. The declarations package
indexes headers by identity. Each header pairs a Core declaration with the
definition kind needed for resolution. The database stores this kind in the
declaration row so resolution can load a header without decoding the body.
The frontend derives the same kind from a completed definition's variant
and member relationship. Diagnostics use the source positions
and declaration names. Specialization applies type arguments to checked
signatures and contracts.

The frontend publishes a [Core program](core/program.strat)
keyed by definition ID. Each variant of `core.Definition` starts
with its declaration. Resolution reads the variant tag and declaration
without decoding the remaining fields.
A function owns its parameters, contract and optional body. A type owns its
shape and invariants. A capability declares its operations. Compiler passes
read the variants directly. The database hashes bodies and contracts
independently. A parameter retains its declared type and mode when they
differ from its binding.

The checker resolves each member to its owner and each implementation
method to its capability method. The implementing type and capability
determine the implementation's definition ID. The database and
code generator use this ID directly.

Each method retains its effective signature and the substitution for
its inherited contract. Specialization projects output arguments from
that substitution. The prover uses the same projection for size change
analysis. The checker discards its lookup scopes and grant decisions
before lowering.

A warm check can leave both the signature and the implementation unloaded.
The pipeline loads the required parts from the database as it prepares
each pass. Proofs can use the contract independently of body invalidation.

## Propagation

An edit schedules resolution, elaboration and inference for the whole
definition. The database stores the Core signature. It compares signature
hashes before propagating changes to dependent components. The hash
includes type facts, bounds, merged method signatures and lookup keys.
The compiler reconstructs these from Core when loading dependencies.
Source annotations and application sites exist only during elaboration.
When inference needs to recheck an unchanged definition, the frontend
resolves its names and rebuilds its elaboration from syntax.

Separate pending sets retain unfinished signature, body and
proof work across commands. The database stores Core bodies,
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

The scheduler uses forward requirements to prepare inputs. Reverse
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
