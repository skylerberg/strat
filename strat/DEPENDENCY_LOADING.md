# Loading dependencies for incremental compilation

The rebuild targets one inference query per pending batch. The budget,
selection rules and failure semantics below constrain the implementation.
The SQLite mechanism for general inference remains open.

## Goal

Infer each pending definition once. A small edit should cost roughly
in proportion to the definitions it affects and the inputs they need.
The compiler should neither decode the entire standard library for each
edit nor schedule repeated attempts at inference as inputs arrive.

[Compiler dependencies](DEPENDENCIES.md) describes the relations stored
by each pass. Loading and invalidation answer different questions.

- **Invalidation** asks which previous results an edit can change.
- **Loading** asks which facts the compiler needs to check the new source.

A stored edge records a dependency of the last successful check. An edit
can remove the edge or introduce a dependency that has no stored edge.
Even an unchanged caller can select a different method if its receiver's
type changes.

## Batch lifetime

| Phase | Inputs and lifetime | Result |
|---|---|---|
| Synchronize | Compare source hashes in the active package versions. Parse each changed file once. Retain its syntax and positions through checking. | Changed, removed and retained declarations. |
| Invalidate | Read the previous successful dependency relations before replacing them. Include unchanged dependents affected by edits. | One pending set. An empty set needs no inference query. |
| Resolve | Reuse parsed files and recover syntax once for each additional pending file. Resolve lexical bindings and form symbolic paths and stable keys from syntax and imports alone. | Local bindings and symbolic references. |
| Infer and elaborate | Establish the current declarations together, including recursive peers. Use the active snapshot for clean dependencies. Discard temporary constraints after elaboration. | Checked Core and the facts actually used, or failure with diagnostics. |
| Publish | Validate typed keys and required membership. Replace complete definitions and their dependencies together. | Stored Core and edges for the next edit. |

An invalidated declaration can still have an old Core blob. Its source
identity can help locate the pending file. Its old signature cannot answer
a typing question. Pending source takes precedence over every stored copy.
Invalidation returns each pending key with its file identity. Resolution
performs no stored name lookup. The inference query checks existence,
kind, visibility and member selection against current declarations and
complete stored Core. All dependency reads for signatures, invariants
and bodies share the same budget.

For `foo().baz().bar()`, if `foo` returns `Widget` and `Widget.baz`
returns `Handle`, the ordinary stored inputs are `foo`, `Widget`,
`Widget.baz`, `Handle` and `Handle.bar`. Reuse a definition across
the entire batch. If `foo` is pending, its new result determines the first
receiver. A call in the body of `Widget.baz` creates no loading obligation
for this caller. A changed return type can change the next selected member
even when the caller's text stays identical.

Separate three outcomes at each lookup.

- A successful lookup selects the typed target. Record lookup facts such
  as owner membership where changes to the set can affect selection.
- A lookup against a complete domain can establish absence. Report the
  same source diagnostic as a clean check. A possible member name alone
  does not establish a required definition.
- A required target absent from the prepared input, a wrong kind or a
  stale row fails batch preparation. Never reinterpret missing input as
  an absent method, `Never` or a request to retry.

[Membership proofs](CORE.md#membership-in-a-selective-load) cover both
the supplied keys and all dereferences a pass can make. A selective batch
contains whole definitions. References inside unread bodies may point
outside it. Refresh dependencies even if the result type is unchanged.
A failure invalidates the previous success. Keep the lookup facts needed
to revisit a failed check after an edit. For example, adding a missing
method can change an earlier rejection. Publish no typed result for a
failed definition or a caller that depends on its missing result.

## Proposed scope of the rebuild

Start at resolved declarations. End at the typed program consumed by
ownership, proof and code generation. Design both boundaries from the
facts their consumers require. Keep parsing, name resolution and
invalidation independent of the choice of solver.

1. Establish the declared types, bounds and contracts needed to check
   mutually recursive definitions. Use the same type rules for annotations
   in signatures and bodies. Check declaration rules such as visibility
   and method placement where their inputs become available.
2. Generate and solve constraints for resolved expressions. Give each
   rule the relevant syntax, bindings and declared facts. Return failure
   with diagnostics or the inferred types, selected definitions,
   substitutions and required conversions. Keep these results local to
   elaboration unless another consumer needs them.
3. Elaborate the solution into Core. Preserve evaluation order, places,
   argument modes, captures, effects, contracts and origins required by
   later passes. Audit each existing field against its readers. Change
   the consumers and storage together when the representation changes.

The current pipeline projects stored Core into interfaces, builds new
interfaces, checks some invariant bodies, copies invariant information
back into interfaces, validates signatures and checks the remaining
bodies. Determine which signature checks depend on the executability
of invariants before removing that ordering. Avoid a second mutable
representation of the same declarations.

The checker uses source text and positions to build runtime assertion
messages. Carry the source origin until the message is needed. Check
provider visibility during selection and grants against selected uses.
Collect monitor dependencies during capability checking. None of these
tasks requires supplying a file table to the constraint solver.

## Core as typed Strat

The [Core design](CORE.md) and [syntax](CORE_SYNTAX.md) specify the facts preserved at each use.

A reader of Core should recognize the language construct and see the
decisions needed to understand it. Keep resolved names, types, implicit
conversions and ownership decisions that later passes would otherwise
have to infer again. Leave storage choices to lowering. Keep intermediate
solver state out of stored definitions.

Consider an owned list literal `[x, y]`. Today [finalization](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/infer/finalize.strat)
builds an array and [inference](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/infer.strat) wraps it in
`StorageFromArray` and `ListFromStorage` calls. An empty list takes a
different storage path. The [MIR builder](mir/builder.strat) consequently
treats a remaining sequence literal as an array.

Propose one typed literal with elements in evaluation order. Its type
distinguishes a list from an array. Ownership needs to know which elements
move or carry views. Proofs need the length, element values and cost.
MIR lowering chooses storage. Check that the cost model accounts for
the actual allocation and that incremental builds track any library
dependencies introduced by lowering. Avoid reconstructing the two calls
independently in each consumer.

### Completeness

Core is the complete program as understood by the frontend. Given a
stored definition and its referenced declarations, a consumer can use
every frontend decision without parsing source, repeating lookup or
inference, or recognizing a pattern of generated calls. Source origins
locate diagnostics. The construct itself must explain its semantics.

- For indexing, preserve the receiver, index, evaluation order, access
  mode and selected operation. A mutable access and an indexed assignment
  can select different methods. Record the instantiation and effects of the selected operation.
  Derive borrow sources in MIR as for an explicit call.
- For a cursor loop, distinguish an existing cursor from a collection
  that needs cursor construction. Preserve the selected operations and
  element binding. An implicit access performed by iteration must remain
  distinguishable from an index written in the body. The [prover](prover/lowering/places.strat)
  currently consults the desugaring origin when checking bounds.
- For a collection literal, preserve any library operation chosen by the
  frontend even if lowering no longer receives a synthetic call tree.
  A dependency introduced solely by lowering belongs to that pass.

Expose implicit and explicit operations through the same Core traversal.
The [dependency collector](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/pipeline/frontend_database.strat) uses callee
identities, instantiations and capabilities. Preserve these edges when
replacing synthetic calls. Loading indexes can project facts from Core.
[Dependencies](DEPENDENCIES.md) that describe lookup decisions beyond the
selected target still belong to the pass that performed the lookup.

For each redesigned construct, compare a clean check with a reload of
stored Core. Check the resolved operations, ownership and proof obligations,
and direct dependencies. Change an implicit target and verify that the
incremental check agrees with a clean check. Also change an unrelated
target and verify that the consumer stays valid.

## Query budget

Use a fixed bound for the entire pending batch after resolution. Start
with a target of one dependency statement. Express the bound at the
database entry point with the existing `cost calls(statements.Sql) <= 1`
contract. The capability is internal to the database package. Each
charged call must execute at most one statement. Include all dependency
reads for signatures, invariants and bodies in the same budget.

No scheduler, retries or per-definition query allowance. A chain of
member selections must fit the same budget as a single call. The bound
alone permits a full scan or a scheduler inside one statement. Review
the query plan and measure rows and bytes decoded separately. The
one-statement target remains unproven for full inference.

## Inference boundary

Both proposals require a failed lookup to have the same meaning as in
a clean check. Neither retries inference when a dependency becomes known.

- **Load before inference.** The query predicts which definitions inference
  will use. Inference runs entirely in memory.
- **Make inference the query.** Inference determines which definitions to
  load as it solves type constraints. Later passes consume the solution.

## Unit of loading

Load complete Core definitions. We rejected splitting signatures from
bodies to preload every signature. That approach changes the storage
model while keeping the cost of a small edit proportional to the number
of declarations in all active packages.

## Alternative considered before the inference redesign

1. Compare file hashes, parse changed files and compare declarations.
   Use the previous dependency graph to invalidate affected results.
2. Resolve names in pending definitions. Record the operations the source
   requires, including member selections whose receivers have unknown types.
3. Try to satisfy those operations for all pending definitions in one
   database query. Use current declarations for edited definitions and
   stored facts for unchanged dependencies in the active package versions.
4. Infer each pending definition once with the prepared inputs. Publish
   the dependencies the successful check actually used. Fetching a
   candidate alone gives no reason to invalidate the caller when it changes.

One query is a hypothesis about dependency loading after resolution.
It excludes source synchronization, invalidation and publication.
Resolution requires no database access.

## Inference as one query for the rebuild

Could inference generate constraints from resolved syntax for all pending
definitions, then solve them in one query against current declarations
and stored Core? For `(if p { f().g().h() } else { k() }).baz()`, syntax
gives us a constraint for each call and a join of the two branch types.
The receiver of `baz` is the result of that join. The solver can identify `k` independently
of the chain. Its expected type may depend on the first branch. It applies the branch typing rule once,
then uses the inferred receiver to look up `baz`. Core construction reuses
the inferred types, substitutions and selected definitions.

One SQL statement would have to use intermediate inference results to
select subsequent rows during its execution. A single invocation of a
Strat solver with indexed reads from a snapshot could issue many SQL
statements. Count those reads separately. Can we keep one implementation
of the typing rules in Strat and still execute one SQL statement?

### Which constraints can syntax determine?

Resolved syntax determines a sequence of typing operations. Some operations
take earlier results as inputs. The [guide](../GUIDE.md) currently specifies left-to-right
type argument inference. The examples below distinguish the old rules from the rebuild.

- [An expected result type](../integration-tests/inference/lambdas/a_call_result_annotation_supplies_the_lambda_return_type.strat)
  binds the result parameter of `apply` before the checker visits the lambda.
- The old checker rejected [a later argument supplying a diverging lambda's result](../integration-tests/inference/lambdas/a_later_argument_supplies_the_result_type_of_a_diverging_lambda.strat).
  The new rule accepts it. Arguments constrain the same call even when
  the first argument needs information from the last.

- [A predicate's postcondition](../integration-tests/inference/a_predicate_method_refines_the_argument_that_its_postcondition_names.strat)
  determines which argument the condition narrows. The true branch needs
  the resulting refinement to resolve a field. Syntax alone cannot name
  the narrowed binding in general.
- [The conditional checker](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/infer/expressions_forms.strat)
  can use the first branch's type as context for the second branch before
  joining their results. The join alone cannot express this dependency.

A call can have one operation in the source even when the signature
determines how many generic parameters to instantiate. Keep instantiation
inside the call rule. A separate constraint representation earns its cost
only if it simplifies the existing bidirectional checker.

### Proposed scope of inference

Allow constraints to flow between arguments of a call and between branches
of a conditional in either direction. Use the expected result, explicit
types and concrete operands before defaulting literals. Check that a
literal fits the selected type. Define a symmetric rule for widening
compatible types and reject ambiguous choices. Preserve evaluation order,
moves, borrows and control-flow refinements.

A lambda can use the surrounding call's constraints for its parameters.
Its exits can constrain its result together. For example,
[the tail expression after `?`](../integration-tests/inference/lambdas/the_lambda_tail_supplies_the_result_type_for_try.strat)
could establish the result type needed to check propagation. An isolated
`fn(x) { x }` still has no concrete parameter type. A method name alone
should never trigger a search across unrelated receiver types.

Keep the type of a local fixed after its initializer. Otherwise a later
use could change the arithmetic or method selected in earlier code.
In particular, [a loop invariant](../integration-tests/inference/specs/loop_invariant_does_not_alter_default_int64_type_of_executable_local.strat)
must never change executable arithmetic. Decide separately whether a
lambda body can constrain its own parameters through ordinary equality
constraints when the call supplies no type.

Compare both argument orders and both branch orders for each proposed
change. Check the inferred types and selected methods of previously valid
programs as well as diagnostics for ambiguous inputs.

### Common types

Use the same common-type operation for branch results and arguments
that supply values of the same generic parameter. The result must be
independent of operand order.

- A representable integer literal adapts to a concrete integer type.
  Distinct concrete machine integer types conflict.
- A variant and its parent sum join to the parent.
- A diverging expression contributes no candidate. A conditional with
  only diverging branches has type `Never`. An explicit nested type
  still supplies information. For example, [passing a `List[Never]`](../integration-tests/inference/a_type_argument_is_inferred_as_never_from_an_argument_s_type.strat)
  to a parameter of type `List[T]` can determine `T`.

Use the carrier when inferring a common type from values. In the
[conditional example](../integration-tests/known-defects/inference/a_conditional_joins_two_variants_of_one_sum.strat),
`Shape.Circle` and `Shape.Square` give `Shape` both as branches and as
arguments to a generic choice function. An explicit union retains its
members even when they cover the entire sum.

### Exact types and refinements

Keep exact type constraints separate from common-type inference.
Check refinement requirements using declared types, control-flow facts
and proofs. A temporary narrowing leaves the declared type of a mutable
place unchanged.

- Given `circle: Shape.Circle`, the result of `identity(circle)` would
  have type `Shape`. Accessing `radius` would need evidence of membership
  in `Circle`. The signature `(T) -> T` alone does not promise to return
  the same value.
- A [mutable argument](../integration-tests/inference/types.mismatch-a_mutable_argument_cannot_widen_a_named_refinement.strat)
  of declared type `Positive` fixes `T` in `mut T` to `Positive`.
  Instantiating `T` as `Int64` would allow the callee to write zero.
- Matching an existing `List[Shape.Circle]` against `List[T]` can bind
  `T` exactly. Widening a value supplies no rule for converting a list.
  A fresh list literal can use context when choosing its element type.
- An explicitly restricted parameter such as [`Box.Full[T]`](../integration-tests/codegen/runs/an_indirect_variant_retains_its_tag_through_generic_widening.strat)
  requires the variant and still allows inference of its payload type.

An exact binding fixes the expected type of every corresponding value
argument. Conflicting exact bindings produce a type error. Infer a common
type from values only when no exact binding exists. For example, suppose
`insert` takes `mut List[T]` and `T`. A `List[Positive]` fixes `T` to
`Positive`. An `Int64` argument requires proof that it is positive,
whichever argument appears first.

### Type constraints

| Source | Requirement |
|---|---|
| Exact binding | `T` equals the supplied type. |
| Value argument | The argument is assignable to `T`. |
| Expected result | `T` is assignable to the expected type. |

Argument and result constraints use the same assignability relation
with opposite positions for `T`. Keep equality distinct. A conversion
that requires proof does not establish type equality.

For a call taking `List[T]` and returning `T`, a `List[Positive]` fixes
`T` to `Positive`. An enclosing `Int64` annotation widens the result
at the call site. The expected result can determine `T` when the inputs
leave it unknown, as in [decoding a record](../integration-tests/inference/a_decoder_infers_its_type_argument_from_the_result_type.strat).

### Callback parameters

Match arity and parameter modes. Check non-mutable parameters
contravariantly and results covariantly. Mutable parameters require
equality. A supplied `fn(Int64) -> Positive` can serve as
`fn(Positive) -> Int64`. Every input the caller can pass satisfies
the supplied function's parameter type. Every result satisfies the
caller's expected type.

The [calling convention](codegen/convention.strat) depends on parameter
modes and representation. Refinements share their carrier's runtime
layout. Check that accepted conversions preserve the calling convention
and that the callback satisfies its effect and contract requirements.

### Callback capabilities

Capability assignability is set inclusion. Infer the least set satisfying
all constraints on each fresh capability parameter. When two callbacks
share `uses generic Granted` and require `Panic` and `Clock` respectively,
infer both capabilities for `Granted`. A pure callback adds no requirements.

Subtract capabilities explicitly allowed by each callback type before
combining its requirements with those of other callbacks. For example,
if a callback allows `RunForever` and `generic Granted`, a callback
requiring only `RunForever` contributes nothing to `Granted`. Check
the instantiated callee's requirements at the call site. A [returned
function](../integration-tests/capabilities/capability_params/returned_only_capability_parameter_not_required_at_call_site.strat)
can require additional capabilities when invoked.

Each callback type may contain at most one inferred capability parameter
in its own `uses` clause. Reject a declaration that asks the compiler to
infer both `A` and `B` from one callback. Either could account for
`Panic`, so there need not be a least pair of sets.

Different callbacks may share a parameter or each have their own.
The enclosing function can combine those parameters in its `uses`
clause, as [heap operations](../standard/collections.strat) do with
`Compare` and `Swap`.

### What one SQLite statement can do

An in-memory SQLite experiment evaluated both conditional examples below
with a subsequent method call. A recursive CTE carried an instruction
position and a stack of types. Two application-defined functions computed
the next lookup key and evaluated one instruction with the returned row.
The query plan used an indexed lookup. A left join preserved the computation
when a lookup failed. An incompatible pair and a missing method both
remained errors in the model.

A direct attempt to join two recursive references failed.
[SQLite permits one reference to the recursive table per recursive SELECT](https://www.sqlite.org/lang_with.html).
Carrying both operands in one row lets the evaluator combine them.
This still requires a lookup for each dependent call.

The prototype used Python callbacks and nominal type names. It did not
decode Core or implement Strat inference. The compiler stores a complete
definition in a blob. Its SQLite bindings would need a way to invoke the
Strat evaluator. Copying a growing stack into every row can cost quadratic
time. Before adopting this approach, compare it with the same ordered
rules using prepared indexed lookups. Include the cost of passing state
across the SQLite boundary and decoding each distinct definition.

## A concrete call chain

Suppose an edit adds `foo().baz().bar()`. Name resolution identifies
`foo`. The syntax gives the order of the calls before the compiler
knows either receiver type.

| Operation | Input | Fact needed for the next step |
|---|---|---|
| Call `foo()` | Resolved definition of `foo` | Its signature returns `Widget` |
| Select and call `baz()` | `Widget` and the name `baz` | The signature of `Widget.baz` returns `Handle` |
| Select and call `bar()` | `Handle` and the name `bar` | The signature of `Handle.bar` determines the result type |

For concrete nominal types with a unique method per receiver and name,
each step determines the next lookup. An index on receiver identity and
member name could support a recursive query if the query can also read
each return type. The number of lookups grows with the chain even in a
single SQL statement.

### Loading each receiver type

Our working assumption is to load `Widget` and `Handle` as complete
type definitions. The compiler can then use the same receiver information
for field and method lookup.
The traversal follows only the member named at each step. Loading
`Widget` does not enqueue its other methods or the types of all its fields.

For a chain of `n` concrete method calls after `foo()`, the query needs
at most `n` distinct receiver definitions in addition to the callees.
Repeated receivers can share one definition. This bounds the number of
extra definitions along the chain. Their size can still vary.

The calls alone give no reason to load every definition referenced by
the callees’ bodies. Later passes may need those bodies. Each pass must
still decide which facts it relies on for invalidation.

## Open questions

### 1. When does a caller depend directly on a type?

Suppose `produce()` returns `Token`. If a caller discards the result,
does knowing the identity of `Token` suffice? Which changes to `Token`
could affect the caller while the signature of `produce` stays the same?
Compare discarding the result, reading a field and calling a method.
Answer separately for inference, ownership and lowering before changing
the stored edges.

### 2. Which receiver types can the loader determine?

Classify the work needed to identify the owner of the next ordinary
method. Assume the relevant signatures are accessible and a receiver
and name identify at most one method. A trivial lookup can still require
an indexed read. Inference still checks the call, bounds and visibility.

- **Trivial** means the owner is explicit or fixed by a declaration.
- **Structural** means the loader follows known type arguments through
  a signature. The examples assume an exact match and no competing
  contextual information.
- **Hard** means the owner may depend on a typing decision. We have no
  general rule yet for loading exactly the required definitions.

| Case | Example | Difficulty | Reason |
|---|---|---|---|
| No subsequent lookup | Discard the result of `identity(x)` | Trivial | No member lookup depends on the result type. |
| Concrete result | `foo().baz()` where `foo` returns `Widget` | Trivial | Read the declared result. |
| Explicit type argument | `identity[Widget](x).baz()` | Trivial | The caller supplies `T`. |
| Fixed outer type | `wrap(x).get()` where `wrap` returns `Box[T]` | Trivial | `Box` owns `get` for every `T`. |
| Concrete field | `foo().field.baz()` where `field: Widget` | Trivial | Read the declared field type. |
| Direct substitution | `identity(x).baz()` where `x: Widget` and `identity[T](x: T) -> T` | Structural | Follow the result parameter to the argument. |
| Nested type argument | `first(xs).baz()` where `xs: List[Widget]` and `first[T](xs: List[T]) -> T` | Structural | Project the element type from the argument. |
| Generic receiver | `box.get().baz()` where `box: Box[Widget]` and `get` returns the element type | Structural | Substitute the receiver's type argument into the method result. |
| Known callback result | `apply(f).baz()` where `f: fn() -> Widget` and `apply` returns the callback result | Structural | Project the callback's declared return type. |
| Repeated parameter | `choose(x, y).baz()` where `choose[T](x: T, y: T) -> T` | Structural | For equal concrete inputs use their common type. Otherwise solve both constraints before selecting the receiver. |
| Concrete expected type | `consume(make())` where `consume` takes `Widget` and `make[T]() -> T` | Trivial | The parameter supplies `Widget`. |
| Generic expected type | `pair(x, make())` where both parameters have type `T` and `x: Widget` | Structural | Use the shared constraint on both arguments. |
| Contextual lambda with a direct call | `map(xs, fn(x) { x.convert() }).first().baz()` | Structural | Follow the element type into the lambda and the result of `convert` back out. |
| Branches | `(if p { f() } else { g() }).baz()` | Trivial for a shared method owner | Check both branches. A branch of type `Never` contributes no receiver. Other joins need separate analysis. |
| Refinements and conversions | `x.baz()` inside a pattern branch | Hard in general | Determine whether the branch changes the receiver used for lookup. |

The [retired checker](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/infer.strat)
used the first binding it encountered. A loader following that rule could
select a receiver before the common type is known. In `choose(x, y).baz()`
both arguments contribute to the same call. The inference rule determines
the receiver once. The loader must not implement its own join.

#### Expected types and lambdas

An ordinary call can receive an expected result type from its context.
A method receiver has a different rule. In `consume(make().baz())`,
the expected type applies to the result of `baz`. The compiler checks
`make()` without that hint before looking up `baz`. If nothing binds
`T`, the compiler reports an inference error. The loader has no reason
to search for methods whose result would fit `consume`.

Suppose `map` takes `List[A]` and `fn(A) -> B` and returns `List[B]`.
For the direct call above, assume `xs: List[Widget]` and no expected
result type. The traversal is acyclic.

1. The first argument binds `A` to `Widget`.
2. The callback parameter gives `x` type `Widget` even though `B` is unknown.
3. If `Widget.convert` returns `Handle`, the lambda result binds `B` to `Handle`.
4. The result of `map` is `List[Handle]`. If `first` returns the element,
   the next lookup selects `Handle.baz`.

[A later argument](../integration-tests/inference/lambdas/a_later_argument_supplies_the_lambda_parameter_type.strat)
can supply the type of an earlier lambda parameter. This changes constraint
flow without changing evaluation order. A missing receiver type never
authorizes a search for every method of the same name.

#### Branches

Load the inputs of both branches, including the branch that never returns.
For `(if p { f() } else { g() }).baz()`, if `f` returns `Never` and
`g` returns `Widget`, the lookup is `Widget.baz`. If both branches
return `Never`, there is no receiver to look up.

The syntax identifies possible sources of a result. It cannot in general
identify the first source whose type differs from `Never`. The loader only
needs to select a receiver when a later lookup depends on the result.
Consider two expressions without an expected type.

| Expression | When the result becomes known |
|---|---|
| `if p { f().g().h() } else { k() }` | Start with `f` and `k` independently. Follow the receiver chain to `g` and then `h`. If the call to `h` has type `Never`, use the result of `k`. |
| `if p { if q { f() } else { g() } } else { h() }` | All three calls are named directly. Join `f` and `g` first. The inner conditional has type `Never` only if both branches have type `Never`. Then the outer join takes the type of `h`. |

For the second expression, if the only choice is skipping `Never`, the
possible sources in order are `f`, `g`, `h`. This shortcut does not
replace the two joins during inference. Each join can report its own error.

An unresolved result is distinct from `Never`. If an intermediate receiver
is `Never`, ordinary method lookup stops there. The loader cannot treat
a missing lookup as evidence that the whole branch has type `Never`.

Can a single query follow a member selection after either conditional
without waiting for inference or following that selection from every
possible result?

Different branch types can have the same method owner. For example,
[`Shape.Circle` and `Shape`](../integration-tests/inference/a_conditional_joins_a_branch_of_a_sum_with_a_branch_of_its_variant.strat)
join to `Shape`. Either branch identifies the owner for an immediate
method call. This does not establish the full type of the join.

When the owner can differ, the loader must account for the possible
results of [`join_branch_types`](https://github.com/skylerberg/strat/blob/f25711fc204742c456e86d99bd514e1910c374e1/strat/type_checker/infer/expressions_forms.strat).
For example, specification expressions can join a bounded integer and
`Integer` to `Integer`. An incompatible pair still needs both branches
checked so that inference reports the mismatch. Which joins can change
the owner of a later lookup, including through a generic result?

Implicit dependencies are a separate question. For operators, indexing,
interpolation, bounds and `provide`, which targets are fixed by syntax,
which depend on the receiver, and which require selecting an implementation?

### 3. Which facts must be available to the query?

Resolution derives the stable key for a newly named `foo` from its path.
How can the query follow a return type through a declaration
edited in the same batch, including mutually dependent declarations?
Which facts can the database index without duplicating type inference
or storing a second representation of Core?

### 4. What happens when the next lookup depends on inference?

For `identity(foo()).baz()`, the signature `identity[T](value: T) -> T`
relates the receiver of `baz` to the result of `foo`. Can the loader use
that relationship to bound the possible receivers while leaving the
choice of `T` to inference?

Can one query return a bounded set of candidates in these cases?
What bounds that set for common method names? How do we distinguish a
missing member from an incomplete set of inputs? Both proposals must preserve
diagnostics. Can inference generate the constraints for a call before
it knows the signature, including when an argument is a lambda?

### 5. How do we evaluate the design?

Inspect the raw frontend result before any test helper loads additional
Core. Compare direct selected IDs, substitutions, edge roles and diagnostic
positions with a fresh check. Exercise a chain added by an edit, a receiver
changed by another pending declaration, a deleted method and a dependency
used only by an unloaded callee body. Repeat the chain in two callers in
one batch. A warm no-op needs zero dependency statements. The other cases
share the same one-statement target regardless of chain length or caller
count. Check which results a subsequent edit invalidates.

Measure statements, rows, bytes decoded and elapsed time separately.
Compare the same edit with and without unrelated methods. Include a
small edit against the standard library and many independent programs
sharing one standard library. Which immutable facts could live for the
lifetime of a worker?
