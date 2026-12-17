# Semantic inputs

The provenance of every semantic input must be apparent from the structure
of the code itself. A reader should be able to start at a pass parameter,
identify the producer and its selection key, and bound the work to supply
that parameter. A trace of successful reads cannot establish any of these
properties for a new body or an unsuccessful lookup.

This audit follows the compiler at `fa1bcb680`. The tables describe the
earliest information available to a selector. The proposed pass boundaries
below are requirements for the database rewrite.

## Three different questions at a call site

Consider `item.scale(count).scale(ratio)` in the
[probe for multiple bounds of the same trait](probes/inference.tests.strat).
The parameter has bounds `Scaled[Int64]` and `Scaled[Float64]`.

1. [Resolution](type_checker/resolve/walk.strat) binds `item`, `count` and
   `ratio`. The two occurrences of `scale` have the same spelling.
2. The enclosing signature supplies both bounds. The trait supplies one
   method signature. This suffices to prepare the two calls in this example.
3. [Inference](type_checker/infer/calls.strat) checks the first call’s argument
   against the candidate bounds. Its choice determines the instantiation.
   The result is `Self`, so the second call uses the same receiver type.
   The second argument selects a different bound.

There is one method declaration, two applicable bound records before
argument checking and two distinct uses of evidence. Loading the signature
once is sufficient. Collapsing the evidence to the method ID loses the
distinction. Publishing every candidate as a callee introduces false
dependencies. A newly visible method can also change the result without
changing the old callee. The lookup key must survive even if no method wins.

## Source operations

The first column partitions the constructors of [Definition, Expression,
Statement and Pattern](syntax/syntax.strat) within each category. A row
describes the operation itself. Children contribute their own requirements.
A fixed identity does not imply a read of a declaration, signature or body.

### Definition

| Syntax | Earlier producer and input | Decision left to the consumer |
|---|---|---|
| `Function`, `MethodDeclaration`, `Theorem` | Resolution supplies header bindings including clauses. The container supplies parameters and inherited requirements. | Elaborate the signature before checking the body. Separate specification uses from executable calls. |
| `TypeDefinition` | Declaration supplies variant and field ownership. Resolution supplies type paths, refinements and clause bindings. | Elaborate field types and compute structural facts over referenced components. |
| `Trait`, `Impl` | Declaration supplies owners and member names. Resolution binds the trait, subject, arguments and bounds. | Interfaces match members to slots, substitute requirements and establish inherited signatures. |
| `Capability`, `CapabilityImpl` | Declaration supplies methods. Resolution binds the capability, implementing type and uses. | Check the implementation against the capability signature. A call also needs the active provider. |
| `Constant` | The header supplies the declared type. The initializer contributes body bindings. | Evaluation supplies the value and any functions contained in it. |
| `Test`, `TestProvide` | The module owns the test providers. Resolution binds declared capabilities and runner references. | Select providers for the test scope. Ordinary functions need no module test inventory. |
| `LawProof` | The enclosing implementation identifies the trait. The trait owns the named law. | Instantiate the law for the implementation and check the proof. |

### Expression

| Syntax | Earlier producer and input | Decision left to the consumer |
|---|---|---|
| `ValueName`, `TypeName`, `ItemReference`, `TypeItemReference`, `SelfValue`, `SelfTypeValue` | Resolution supplies a target or a failed lookup key. A parameter points to its owner. | Read a declared signature or the local type. A local binding alone supplies no nominal head. |
| `Member`, `TypeMember`, `Call` | Resolution can bind a qualified path. A remaining member has a name and scope. | Distinguish construction, static, instance, capability and indirect calls. A field needs the receiver layout. |
| `Bracket` | Resolution distinguishes type arguments, indexing and a method bracket. | Apply type arguments or select access by receiver and use mode. |
| `Integer`, `Float`, `True`, `False` | Syntax supplies the literal. Primitive identities are fixed. | Apply contextual type constraints and numeric defaulting. |
| `String`, `List`, `Map` | Syntax supplies parts or elements and the possible literal protocols. | Choose the representation, conversions and generated calls described below. |
| `Prefix`, `Binary`, `Range`, `Try` | The operator determines the protocol or built-in operation. | Operand types determine evidence, range element type or the success and failure types. |
| `Mode`, `Is`, `Match` | Syntax supplies mode or patterns. | Check access, refine the scrutinee and check coverage against its type. |
| `Tuple`, `Parenthesized`, `Block`, `If`, `Return` | Parents supply expected types. The function owns the return type. | Propagate constraints, join branches and apply conversions. |
| `Lambda` | Resolution binds parameters and free names. Annotations supply explicit types. | An expected function type can supply missing parameter types. Infer captures from uses. |
| `With` | Syntax supplies update paths. | The base type determines the record fields and expected values. |
| `Provide` | Resolution binds implementation expressions. | Check the body with the supplied capability implementations. |
| `Quantified` | Resolution binds the domain type or collection and pattern. | A collection binder needs iteration. A type binder supplies the variable type directly. |
| `Echo` | Resolution binds the operand. | Propagate the expected type to the operand. |
| `Todo`, `Unreachable`, `Break`, `Continue` | The enclosing control context supplies the destination where applicable. | Check control flow. No source name lookup is implied. |

### Statement

| Syntax | Earlier producer and input | Decision left to the consumer |
|---|---|---|
| `Let`, `Expression` | Resolution supplies bindings and annotation paths. | Infer the initializer or expression and bind the pattern. |
| `Assignment` | Syntax supplies the place and operator. | Distinguish direct writes, indexed assignment and mutable access. |
| `For`, `While` | Syntax distinguishes iteration from a condition. | Choose an iteration protocol from the iterable type or check the condition. |
| `Concurrent` | The language identifies the task capability. | Check the task bodies and capture modes. |
| `Proof`, `Assert` | Syntax distinguishes proof and assertion sites. | Retain logical references and discriminate evaluated assertions when selecting executable inputs. |

### Pattern

| Syntax | Earlier producer and input | Decision left to the consumer |
|---|---|---|
| `Wildcard`, `Binding`, `Alternatives` | Resolution establishes local bindings. | Propagate the scrutinee type and reconcile alternatives. |
| `QualifiedConstant`, `Literal`, `PatternRange` | Resolution binds qualified constants. Syntax supplies literal endpoints. | Select comparisons and obtain constant values for coverage when required. |
| `Variant`, `Record`, `Tuple` | Resolution can identify explicit constructors. The type declaration owns fields and variants. | Instantiate components from the scrutinee and determine exhaustiveness. |

## Where the key becomes available

### Names and receivers

[Target and Bracket](type_checker/resolve/resolution.strat) preserve the
difference between a declaration, a local node, a parameter, a field name
and a method bracket. Preserve this distinction at the pass
boundary. Three operations with similar names need different inputs.

* [Resolution's find_head](type_checker/resolve/resolve.strat) examines a
  syntactic path. A resolved direct call can request its signature by ID.
* [The solver's read_head](type_checker/infer/solver.strat) normalizes a
  type and calls `solve_head` for a variable. In `check_method_call` this
  follows checking the base and refining the read. Sealed methods, numeric
  defaulting and stripping access modes also affect the receiver.
* [The interface's find_head](type_checker/interface/impls.strat) extracts
  a nominal key from a type. That key is useful only after the preceding
  decisions have exposed a head.

[Method lookup](type_checker/infer/method_lookup.strat) first tries a
visible inherent method. `list_implemented_trait_lookups` enumerates trait
methods by name before checking visibility. Dot calls prefer instance
candidates. An ambiguity is observable. Array forwarding can select a list
method when ordinary candidates fail. A selector that returns only the
previous winner can suppress an ambiguity or miss a newly preferred method.

For a concrete annotated receiver the selector can start with the receiver
and name. For `f(x).g().h()` the result of `g` can supply the first key for
`h`. The chain has no fixed depth. A [lambda](type_checker/infer/lambdas.strat)
can also receive its parameter type from the expected function type of a
call argument. Following the written base outward misses this flow in the
opposite direction. Neither example justifies loading every implementation
of every type mentioned in the body.

### Obligations

[TypeBound and TraitReference](type_checker/types/types.strat) already
express a subject and a trait with arguments. An interface can publish each
direct requirement as a type expression in the declaring owner's parameters.
The use supplies a substitution and evidence scope. These two cases share
that representation.

| Producer | Requirement | When to apply it |
|---|---|---|
| Trait header declaring `Ordered` requires `Equal` | Keep the subject and substitute the trait arguments into the supertrait. | When deriving bounds from `Ordered`. |
| Implementation of `Ready` for `Box[T]` requiring `T` to implement `Tagged` | Substitute the matched argument for `T`. For `Box[Shape]` the subject becomes `Shape`. | When testing this candidate, in the scope for required bounds. A rejected candidate supplies no evidence. |

[close_parameter_bounds](type_checker/interface/properties.strat) also
propagates output parameter bounds. [find_evidence_tracking_forwards](type_checker/interface/impls.strat)
checks built-ins, tuple elements, parameter bounds and forwarding. For
nominal subjects, `list_matching_impls` enumerates a head and trait bucket,
checks visibility and matches inputs. Evidence for a required bound can
bind an output used by a subsequent requirement. Independent expansion of
all requirements with the initial substitution is unsound.

A shared representation therefore needs the owner, subject expression,
trait arguments and the rule for applying the requirement. The owner
distinguishes a premise of one candidate from an unconditional consequence.
The structural work includes each attempted substitution, the size of its
terms and every premise tested, including failed alternatives. A bound on
the number of distinct trait IDs says nothing about that work.

[Inference's TraitMethod](type_checker/infer/tables.strat) carries the
subject, trait reference, method and instantiation. In
[frontend persistence](pipeline/frontend_database.strat),
`TypeReferences.visit_trait` inserts the trait ID into a set. Walking the
arguments also collects their referenced definitions. The set serves
declaration loading. Reconstructing the application from that projection
is impossible. Keep the application in the typed result and let its producer
publish the direct dependencies needed for selection. A generic call can
still require a dictionary supplied by its caller.

### Implicit operations

The language fixes a finite set of identities for each of these operations.
The table distinguishes the condition for a use from the target of that use.
Testing an identity requires no payload. Forming a call may require a
signature. Executing the call can require a body.

| Operation and producer | Information available before inference | Information established by the producer |
|---|---|---|
| [Operators](type_checker/infer/operators.strat) and [patterns](type_checker/infer/form_patterns.strat) | Operator spelling identifies arithmetic, negation, equality or ordering. | Operand types and the selected built-in or method determine the actual call. |
| [Access modes](type_checker/infer/modes.strat) and [assignment](type_checker/infer/statements.strat) | The access site distinguishes reads, mutations and assignments. | The place and mode determine `Index.at`, `IndexMut.at_mut` or `IndexAssign.assign` where applicable. |
| [Iteration](type_checker/infer/loops.strat) and [loop formation](type_checker/infer/form_loops.strat) | Iteration admits range, element and cursor operations. | `LoopElaboration` distinguishes an integer range, counted elements and a pulled cursor. Only the selected form needs its methods, including generated cursor operations. |
| [Collection checking](type_checker/infer/collection_literals.strat) and [literal formation](type_checker/infer/form_literals.strat) | List and map syntax admit built-in representations and `FromElements` or `FromEntries` conversions. | `build_list_literal` uses different storage intrinsics for empty and populated lists. Both branches call `List.from_storage`. The source need never spell that name. |
| [Final checks](type_checker/infer/final_checks.strat) and literal formation | String parts and conversion sites admit display, template and conversion protocols. | Final checks choose methods. Formation introduces helpers such as string append and template validation. |
| [Call formation](type_checker/infer/form_calls.strat) and [solver](type_checker/infer/solver.strat) | Language identities include `Copyable`, `Equal`, `Ordered`, `Hash` and `Encode`. | Distinguish a built-in decision, a required bound and an emitted call. A test of `Copyable` alone supplies no executable edge. |

The owner of a generated call must specify its fixed inputs alongside the
lowering rule. A second syntax walker predicting generated callees would
duplicate those rules. A pass can receive the signatures of the fixed
helpers admitted by the selected forms together. Only actual generated
calls contribute executable dependencies.

## Where the database loses selectivity

### A false dependency from two real references

In [implementation_dependents_sql](database/store.strat), a changed
implementation for subject `A` and trait `T` selects definitions with a
`MirReference` to `A` and **any** dependency on `T`. The join equates the
consuming definition. It cannot equate the obligation.

Consider a body that uses `Equal` on `A` and `Hash` on `B`. If its stored
rows include a reference to `A` and an edge to `Hash`, changing `Hash` for
`A` satisfies the join even when the body never asks for that combination.
This follows from the join predicates alone. A distinct result set cannot
repair the false match.

For each changed implementation, count the dependent packages visited,
then the receiver rows in each package. For each receiver row count the
matching trait rows of that consumer across all input kinds. The final join
emits the sum of those counts. Even zero output can require a probe for
every receiver row. Repeated changes for the same head repeat that work.

The producer that requests evidence knows the **paired** subject and trait,
including input arguments and scope. That request determines sensitivity to
candidate changes. A selected implementation separately determines which
code or contract is consumed. Reverse selection should start at the changed
candidate's lookup key. A reverse index on the same relation suffices.
Preserve negative and conditional lookups that affect the result. Recording
only successful dispatches would miss a newly applicable candidate.

### Work before inference

| Current operation | Size before filtering | Required boundary |
|---|---|---|
| [load_snapshots](database/store.strat) and [prepare_and_sync_frontend](pipeline/frontend_database.strat) | Two statements return file stamps including imports and every declaration blob in the synchronized packages. `group_declarations` partitions those blobs even for unchanged files. | Compare file identities and hashes first. Select old definitions for changed or removed files, including deleted names. Return no declaration payload for an empty selection. |
| [inference_inputs](database/store.strat) | `external_inputs_sql` considers external declarations and structural targets. `load_graph` separately reads external edges. A single `extend_graph` statement constructs adjacency lists for the entire result. | Start at selected consumers and traverse the required roles once. Project declaration payloads from the reached keys. Remove the alternative in-memory traversal in [declaration loading](pipeline/declaration_database.strat). |
| `list_inference_seeds` | In addition to resolved names, `add_module_traits` visits every declaration of each distinct local or imported module in the batch. The visited set is local to the batch. | Supply the selected signatures, scoped lookup candidates and explicit obligations. Preserve the distinction between a missing declaration and a lookup outside the supplied inputs. |
| [Frontend body loop](pipeline/frontend.strat) | In the external graph branch, fresh references extend the closure after `infer_all`. Each nonempty frontier can run preparation again. The visited set limits reachability work, leaving the number of preparation calls dependent on depth. | Separate body selection from inferring the types of calls. Checking a caller against a signature must not require inferring the callee body. |

The final branch of [declaration_edges_sql](database/store.strat) joins an
implementation to its siblings in the same package and module with the same
subject head. A group of k implementations alone contributes k(k − 1)
ordered pairs, even when no selected body needs that group. The SQL call
bound is one. The intermediate relation is quadratic. A consumer requiring
a group can select its members once by group key. A consumer requiring
evidence needs the narrower obligation key. Neither requires a persistent
or transient clique.

For a selected set of distinct lookup keys, count the sum of the sizes of
their indexed candidate buckets **before** visibility and argument tests.
If the index has only the name, every same-named declaration counts. Joining
sites before grouping keys multiplies each bucket by the number of sites
sharing its key. Sharing a candidate bucket still leaves per-site type
checking. In `solve_selected_goals` the scan cost alone is the sum of pending
goal counts over iterations, including unselected goals. No database call
belongs inside that loop.

### After inference

| Consumer | Authoritative producer | Work the current reader repeats or broadens |
|---|---|---|
| [MIR loading](pipeline/mir_database.strat) | Lowering knows calls, function values, evidence, local types and evaluated assertions. | `load_mir_closure` loads interfaces and MIR by frontier and then calls `list_graph_references`. A chain of depth d can cause d loading rounds. Select by the direct executable edges, adding assertion edges only for evaluation. |
| [Evaluation](pipeline/evaluation_pass.strat) and [run closure](pipeline/codegen_database.strat) | Evaluation knows the function values and dictionaries in a computed constant. | `load_run_closure` walks resulting values and starts another MIR closure. A chain of newly evaluated constants can repeat both operations. `collect_constant_functions` visits every nested field, array and storage element and adds code passed with each function value. Stored values can supply direct edges. Fresh values need a separate argument for completeness before execution. |
| [Proof preparation](pipeline/proof_database.strat) | Typed terms supply logical uses. Proof analysis supplies recursion, contract and body requirements. | `prepare_proof_closure_in_database` loads an active declaration graph and processes frontiers. `list_builtin_array_prover_impls` visits five trait buckets. `include_trait_impls` enumerates every implementation for each built-in head and required trait before deduplication. Select a proof's inputs without decoding the proof to discover them. |
| [Code generation](pipeline/codegen_database.strat) | Lowering and layout computation know the selected instantiations, layouts and source sites. | Stamp loading covers active packages. `insert_impls_of_types` appends every implementation of each seed type. `expand_transitive_type_definitions` visits reachable fields per item. Sharing direct field lists still permits repeated closure walks for shared layouts. |

### Publication

[stage_dependencies and replace_dependencies](database/writes.strat)
bound SQL calls by two and four respectively. For a submitted batch of n
owners and m outgoing rows, staging processes n owner rows and m edge rows
even if every edge survives. Conflict handling avoids duplicate persistent
rows after this work has occurred.

Exclude clean owners before constructing a batch. For a recomputed owner
compare the producer's direct relation with its previous relation and submit
only additions and removals. A transition to zero edges must remove the old
rows. Equality of the body payload and equality of its outgoing relation
are different tests. Account for the comparison itself, including any old
rows read. Zero writes does not imply zero comparison work.

## What remains to establish

The source audit covers all four constructor families above. It does not
establish a closed input set for every fresh definition. Two cases determine
whether the proposed pass boundaries suffice.

1. **An inferred receiver can expose another signature.** Start with a cold
   body containing a chain of methods with inferred intermediate types.
   Show how the selected inputs contain every applicable candidate, including
   forwarding and conditional bounds. Bound the intermediate candidates
   without multiplying every same-named method by every reachable type.
   Replaying the solver during selection would compute the same facts twice.
2. **A computed constant can expose another function.** Start with no prior
   evaluation result. Trace the possible function values from their producers
   through construction, calls, storage and projections. Determine whether
   the executable inputs already cover them and how large the conservative
   set can become. An edge from yesterday's evaluation cannot establish
   completeness for a changed initializer.

Both cases distinguish predicting a winner from bounding a sufficient set
of inputs. Neither proves a language restriction necessary. If the only
available choices require an unbounded sequence of database calls, unrelated
program data or a second implementation of inference or evaluation, pause
before changing the language or relaxing the selection criteria.

For each proposed replacement, review the whole path from producer to
consumer. An unchanged check must materialize no declaration or dependency
graph. An edit must load metadata proportional to the relevant closure.
Each dependency has one producer and one persistent representation.
Each selection traverses its relationships once. Unchanged edges incur no
publication work. Statement bounds follow from the fixed sequence of
operations, and intermediate cardinalities follow from their keys.
Progress uses selected counts and database aggregates. Delete superseded
paths and compare the combined code size and performance with the baseline.
The replacement must be smaller and faster. Measurements verify these
properties only after the structure explains them.
