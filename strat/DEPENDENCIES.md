# Compiler dependencies

Each compiler pass defines its input relations. A row identifies the
package and definition that consume an input, the input role and the
target definition or lookup key. The database resolves package versions
through the active package graph. The primary key groups rows by consumer.
The reverse index finds consumers of a changed target.

The database stores the union of these relations in
`declaration_dependency`. Only the database assigns integer tags.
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
| Resolution | Member names | A member lookup and its candidate declarations share a name key. |
| Interfaces | Supertraits | Evidence for a trait requires evidence on the same subject. |
| Interfaces | Parameter bounds | A generic parameter imposes a trait requirement on its argument. |
| Interfaces | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. |
| Interfaces | Provided members | A visible implementation can change method selection for this receiver and name. |
| Inference and lowering | References | The typed definition and MIR local types refer to these declarations. |
| MIR | Executable inputs | Calls, function values, dictionaries and constant reads supply runtime code. Inherited methods also require the trait body and implementation evidence. |
| MIR | Assertion inputs | Evaluation also needs the calls in evaluated assertions. |
| Core | Logical inputs | Proof preparation follows the direct targets of typed terms. |
| Evaluation | Constant functions | Runtime code uses functions and dictionaries in the resulting value of a constant. |
| Inference | Method lookups | A trait method call depends on lookup for this receiver and method name. |
| Evaluation | Evaluated calls and pattern constants | Evaluation or exhaustiveness checking used these definitions. |
| Proof analysis | References and non-aborting calls | These direct graph edges support recursion, evaluation, cost and abort analysis. |
| Proof | Contracts | The proof relies on these specifications. |
| Proof | Bodies | The proof needs bodies such as constants, recursive peers and members of an implementation. |
| Proof | Evaluation roots | A change to a reachable executable body can change an evaluated result. |
| Proof | Cost roots | A change to a reachable cost input can change the bound. |
| Proof | Non-aborting roots | A change to reachable run sites can invalidate a non-abortion assumption. |
| Code generation | Item metadata | A fragment depends on its layouts, instantiations, links, source sites and the types of its owner. |

Resolution classifies bindings by their source positions.
The type walk visits trait references and capability conditions as well as
ordinary type arguments. The body walk follows calls, evidence,
substitutions, patterns and places. Inference supplies the resulting
references to the scheduler and passes them to lowering for publication.
The evaluator receives the pattern constants from the same walk.
Code generation supplies the inputs of each emitted fragment separately.

## Propagation

A source change schedules resolution. A body edit can retain a stored
interface. An interface component propagates changed interface hashes to
the next components. Signature checking runs once over the selected
definitions. Separate pending sets retain unfinished resolution,
interface, body and proof work across commands.

The interface hash covers typed signatures and type facts. MIR publication
compares typed contracts separately from body hashes. A change to a
postcondition invalidates proofs that rely on the contract. It leaves
the MIR of callers with unchanged signatures intact. A changed body
invalidates its own proof and direct body consumers. The reverse reference
closure carries the cost change separately. A function with a declared
allocation bound can return a different integer without affecting the cost
of a call. A changed contract or changed run sites can affect that cost.
The prover can infer allocations from implementations of `Default`,
`Equal`, `Hash` and `Ordered`. A changed implementation body therefore
affects those costs even when the signature stays equal. Missing run
information requires conservative invalidation. Evaluation still depends
on the executable body in all these cases.

A change can affect several paths through a recursive group. The recursive
query deduplicates by package, definition, body change and cost change. A path carrying
a cost change must survive even if another path reached the same definition
first. The database materializes the affected consumers once for proof and
artifact invalidation.

## Boundaries

The scheduler uses forward requirements to prepare inputs. Reverse
invalidation uses the previous program's relations. An evaluation can
require both branches to be available even though only one branch ran.
A new call requires its current callee even when the previous definition
had no such edge.

A recursive SQL statement selects executable inputs. A fresh definition
replaces its stored edges even when the new body has no outgoing edges.
Evaluation follows constant initializers. Runtime selection follows the
functions in constant values. Dictionary selection can include unused
methods of a satisfied bound.

A single statement selects pending bodies, their declaration inputs and
previous instantiation edges. Only a nonempty set of required bodies
activates implicit standard library inputs. The database matches member
names to declarations and restricts implementations to candidate subjects.
A supertrait keeps the implementation receiver. A parameter bound can
require a different receiver. Selection currently approximates that
argument with the direct input set. Inference checks the substitution
and visibility of each candidate.

Proof selection starts at pending roots and follows logical inputs.
It returns the outgoing relations of reached definitions. Package linking
batches work across packages. Forking copies each table in the schema
in a fixed number of statements independent of the number of packages.

## Acceptance criteria

The database owns the program. It selects work before a compiler pass
constructs its inputs. The following criteria apply to the combined change.

1. An unchanged check materializes no declarations or dependency graph.
2. An edit loads metadata proportional to the relevant dependency closure.
   An unrelated package, module or implementation contributes no inputs.
3. Each semantic dependency has one producer and one persistent representation.
   Forward selection and reverse invalidation use the same rows.
4. Each selection traverses its relationships once. Resolution and stored
   semantic dependencies determine the inputs of inference before it runs.
5. Unchanged dependencies incur no publication work, including staging.
6. Each selection and publication has a constant SQL statement bound visible
   in the implementation. Graph depth and input size cannot affect that bound.
7. Each pass declares its inputs. Progress uses selected work and database
   aggregates. Reporting never requests declarations.
8. The implementation completely replaces the code it supersedes. Remove
   obsolete representations, APIs, traversal paths and tests of retired
   mechanisms. Preserve tests of semantic properties.
9. The resulting compiler must be faster. Compare cold checks, unchanged
   checks, a single edit and a multi-file edit on the same machine and sources.
   Investigate regressions in individual phases as well as total time.
10. The combined implementation must be smaller and have fewer concepts.
    Compare production code against the base independently of test and
    documentation changes.
11. The structure of each database operation must make its asymptotic
    work apparent. Identify the keys that bound every intermediate
    relation, including recursive frontiers and join results. Account
    for candidate rows examined before filtering or deduplication.
    Query counts, query plans and benchmarks verify those bounds.
