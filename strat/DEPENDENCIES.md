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
| Resolution | Absent names | Introducing a declaration at this name can change resolution. The lookup key survives absence. |
| Interfaces | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. |
| Interfaces | Provided members | Adding a visible method can change lookup for its receiver and name. |
| Inference | References | The typed definition and its evidence refer to these declarations. |
| Inference | Method lookups | Finding a method depends on the receiver and the method name. |
| Evaluation | Evaluated calls and pattern constants | Evaluation or exhaustiveness checking used these definitions. |
| Proof analysis | References and non-aborting calls | These direct graph edges support recursion, evaluation, cost and abort analysis. |
| Proof | Contracts | The proof relies on these specifications. |
| Proof | Bodies | The proof needs bodies such as constants, recursive peers and method bodies. |
| Proof | Evaluation roots | A change to a reachable executable body can change an evaluated result. |
| Proof | Cost roots | A change to a reachable cost input can change the bound. |
| Proof | Non-aborting roots | A change to reachable run sites can invalidate a non-abortion assumption. |
| Code generation | Item metadata | A fragment depends on its layouts, instantiations, links, source sites and the types of its owner. |

The pipeline computes bindings from resolved targets and source positions.
The database stores the binding edges. Resolved names, brackets and holes
exist only during frontend checking.
The type walk visits bounds and capability conditions as well as
ordinary type arguments. The body walk follows calls, evidence,
substitutions, patterns and places. Inference supplies the resulting
references to the scheduler and passes them to lowering for publication.
The evaluator receives the pattern constants from the same walk.
Code generation supplies the inputs of each emitted fragment separately.

## Core

The [Core package](core/strat.toml) defines declaration identities, types,
checked definitions and their traversals. It depends on the standard library
catalog and compiler support. The [semantics package](semantics/strat.toml) indexes declarations,
formats types, specializes signatures and checks exhaustiveness. It depends
on Core, the standard library catalog and compiler support. The type checker
owns parsing results, name resolution, elaboration and inference. Lowering,
ownership checking, evaluation, proving and code generation receive source
locations separately from the checked definitions.

The frontend publishes a [Core program](semantics/program/program.strat)
keyed by definition ID. A checked definition has one variant for its kind.
A function owns its parameters, contract and optional body. A type owns its
shape and invariants. A capability declares its operations. The compiler
projects the signature, body and contract from the definition. A parameter
retains its declared type and mode when they differ from its binding.

Lowering derives member and provider indexes, generic bounds, type
properties and method signatures from Core. The driver
discards name resolution and inference results before lowering. The pipeline
keeps source locations for diagnostics and tracks pending definitions.
For checks without compile-time evaluation, lowering indexes the loaded
signatures, their members and the definitions referenced by the checked
bodies. The pipeline keeps the package declaration indexes for scheduling
later passes. Compile-time evaluation can reach stored bodies outside that
set, so its input includes the complete declaration list.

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
