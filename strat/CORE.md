# Core as typed Strat

Start with the [complete abstract syntax](CORE_SYNTAX.md). The
[joint checkpoint](https://github.com/skylerberg/strat/blob/a70cbb90ce4bbcd43e982f92579bae19aafae890/strat/CORE_SYNTAX.md)
records the decisions Skyler and Codex made together and the questions
left open at that point. The [completion notes](CORE_DECISIONS.md)
explain Codex's subsequent decisions and the checks needed to adopt them.
The [frontend design](DEPENDENCY_LOADING.md) covers inference and loading.

The syntax defines the complete fields for each form. Examples below
show only the fields relevant to the decision.

A stored definition and its referenced declarations must explain every
decision the frontend made. Loading a definition must preserve its
meaning without the original source, a running solver or a repeated
lookup. A source origin identifies where to report a diagnostic.

Desugar in Core when ordinary typed expressions and places let
multiple consumers share the same semantics. Keep a construct explicit
when consumers need to recover it by inspecting the generated code.

## Definition identity and ownership

Each definition owns its facts. Store each relationship in one place
and use the narrowest applicable ID for each reference. Derive reverse
indexes of Core relationships from those references.

For example, `List[Element].zip[Other]` records its owner in the method
variant of `FunctionKind`. The common declaration header needs no second
owner field. An index can enumerate the methods of `List` without a
method list in the type definition.

Fields and variants form the ordered shape of a type. Keep them in the
type definition and use indices relative to that shape. A dependent
definition records a dependency on the shape when it uses those indices.
A change in field or variant order must invalidate affected selections.

### Frontend dependencies

Core records the checked program. Each frontend pass records the
inputs it relied on to produce that program. The [frontend](pipeline/frontend_database.strat)
combines references from Core with dependencies discovered during
resolution, elaboration and validation. Refresh those dependencies
even when the resulting Core is unchanged.

For example, [resolution](type_checker/resolve/walk.strat) records the
reference to `width` in `Array[UInt8, width]`. Elaboration evaluates
the constant. If `width` equals four, Core stores exactly the same type
as for `Array[UInt8, 4]`. Equality, hashing and specialization use the
evaluated length.

Test replacing `width` with another constant of equal value. The
dependency must move to the new constant. Changing its value must then
invalidate the declaration and yield the same result as a clean check.

### Pattern annotations

Keep the [pattern annotation](core/root.strat) cases. `Inferred`
records that the programmer supplied no annotation. `Explicit` records
the origin and shares the pattern's type. `Adjusted` also stores the
declared type when it differs. Check the declared type for generic
parameters in evaluated assertions. An annotation alone requires no
synthetic conversion.

### Typed references

The current [program](core/program.strat) stores every definition in
one map. A failed lookup of a type can mean either that the definition
is absent or that the ID names another kind of declaration.

Use a sum for `DefinitionId`. Each variant is the key type for its
corresponding table. Use the existing stable key as the payload of each variant.
The sketch omits unrelated definition kinds.

```text
DefinitionId = Type(key) | Function(key) | Capability(key) | Operation(key)

Program(
  types: Map[DefinitionId.Type, Definition.Type],
  functions: Map[DefinitionId.Function, Definition.Function],
  capabilities: Map[DefinitionId.Capability, Definition.Capability],
  operations: Map[DefinitionId.Operation, Definition.Operation],
)
```

An operation's owner has type `DefinitionId.Capability`. A dependency
edge can accept the full sum. Keep each definition in exactly one map.
A general lookup dispatches on the ID. A typed lookup already knows
the table and result type. Check the kind against the declaration when
resolving source or loading a stored reference. A declaration that
changes kind must invalidate references to its former identity.

Keep the `Definition` sum for passes that operate on any definition.
[Lowering to MIR](mir/builder.strat) builds graphs for function bodies,
tests, constant initializers and runtime invariants. It can return
`NoCode` for a declaration with no executable work. [Core traversal](core/core_walk.strat),
[body and contract hashing](compilation/mir_database.strat) and
[decoding](workspace/root.strat) also consume the sum.

A typed table stores the corresponding variant directly. A consumer
can [widen a borrowed variant to a view of the sum](../integration-tests/inference/a_view_return_widens_a_variant_to_its_sum.strat).
A generic pass can then match the definition without copying it or
looking up its ID again. Keep the match exhaustive so adding a new
definition kind requires a decision about its lowering.

Distinguish kind from membership. An ID of the correct kind can be
absent in a selective load. Require the batch to contain the references
a pass will follow. A [map lookup](../standard/map.strat) can rely on
a proof of membership. Check separately that an implementation method
targets an operation of the capability it implements. Typed keys alone
cannot establish either property.

The [database](database/schema.strat) currently stores a declaration
kind alongside the stable key. [Declaration kinds](support/language.strat)
distinguish functions from methods but group several kinds of methods
together. A Core ID identifies the table containing a definition.
For example, a free function and an ordinary method both have
`DefinitionId.Function`. A capability operation has
`DefinitionId.Operation`. Preserve the source distinction during
resolution and derive the Core ID from the resolved declaration.

### Membership in a selective load

Requiring every reference in every loaded definition to resolve in memory
would force transitive loading. Suppose `f` calls `g` and `g` calls `h`.
A pass checking `f` against the declared signature of `g` can load all of
`g` without loading `h` when only the body of `g` mentions `h`.

Prove membership for every ID a pass may dereference. Batch preparation
establishes that guarantee on success. The pass requires the same
guarantee for the same tables. For example, a pass that reads types
has two proof obligations.

1. Every required type ID is a key in the loaded type table.
2. Every type lookup in the pass uses a required ID.

The first obligation covers the rows returned by the database. The
second connects the dependency traversal to the consumer. A complete
response to an incomplete request satisfies only the first obligation.
Use the existing dependency relation in both proofs. A helper that
looks up a single type can require just `types.contains(id)`. Its
caller proves that fact from the batch guarantee.

Pass a borrowed definition directly when the caller already has it.
Use [map indexing](../standard/map.strat) when the caller can prove
membership. Keep optional results for lookups where absence is meaningful.
A missing required input fails batch preparation. It must never become
a source diagnostic or trigger another query.

Start with [MIR lowering](compilation/ownership_pass.strat). Establish
that every ID selected for lowering belongs to its table. Ordinary
lowering can consume the definition directly. [Reflection](specialization/root.strat)
also reads types after substitution. A proof for the selected IDs alone
does not justify those reads. Test whether the same traversal that
collects dependencies can establish coverage for the reflected types
without a second walk or a second description of the dependencies.

## Types

A Core type answers which type the program uses at a particular site.
Its declaration owns the definition of that type. For example, a use of
`List[Positive]` refers to two declarations. It carries neither the
fields of `List` nor the invariant of `Positive`.

| Form | Information at the use |
|---|---|
| Named type | Declaration identity and ordered type arguments |
| Variant or variant union | Applied sum type and a nonempty set of variant indices |
| Type parameter | Identity of its binder and position |
| Primitive, `Integer`, `Never` | Builtin identity with distinct specification and divergence rules |
| Array | Element type and evaluated length |
| Intrinsic storage or shared value | Intrinsic constructor and element type |
| Anonymous tuple | Ordered element types |
| `view T` and `mut T` | Borrow kind and referent type |
| Function | Ordered parameter types, modes, proof flags, result and effect requirements |

This is a list of semantic distinctions. The [current type definition](core/types.strat)
already expresses many of them. Avoid introducing a second type tree for
the solver's output.

### Derived type properties

[Type properties](type_properties/root.strat) computes a summary for
each declaration. Mutually recursive types reach a fixed point together.
A generic summary can express that a record is plain if its element
type is plain. Consumers apply the summary to actual arguments and bounds
through shared functions. They need no traversal of the record's fields
to answer that question.

Defer changes to type property storage. Keep the summary on the Core
type definition. Load and publish
them together. Consumers use the shared property rules, which already
accept a lookup by definition ID. Moving the summary later would change
storage and lookup without changing the rules for reads, borrowing or
generic bounds. Even view layout currently affects view normalization.

A nested field type can change an enclosing type's properties while
the enclosing declaration's source stays unchanged. Recompute affected
summaries and propagate changes to consumers. Check that an incremental
edit of this kind agrees with a clean check. Revisit separate storage
if measurements show that decoding summaries or loading their enclosing
definitions dominates selective loading.

### Named types and refinements

Keep the identity of a named refinement. Its declaration supplies the base
and invariant. A selected method carries its resolved target even when
lookup used the refinement's carrier. Widening a value records the change
at the use. The binding retains its declared type.

Represent an anonymous variant restriction once on the applied sum.
A singleton set represents a single variant. Sort and deduplicate indices
in declaration order. An unrestricted sum and an explicit set covering
every current variant remain distinct. Adding a variant must leave the
explicit set unchanged after rechecking. An index is meaningful only
against its owning declaration. Changing the variant order must invalidate
dependent selections before reuse.

For example, consider a parameter `items: List[Positive]` and a call
`let n: Int64 = first(items)` where `first` takes `List[T]` and returns
`T`. Core records the following decisions.

| Site | Checked fact |
|---|---|
| Argument | The element type is the declared refinement `Positive`. |
| Call | The selected definition is `first` with `T = Positive`. |
| Result | The call returns `Positive`. |
| Initializer | Widening to `Int64` supplies the binding's type. |

The [dependency traversal](DEPENDENCIES.md) must see the named types
and the instantiated callee even though the final binding type is primitive.

### Borrow types and parameter modes

Each parameter has a passing mode (`read`, `own` or `mut`) and a value
type. Keep the mode on the parameter. Type substitution acts on the
value type and preserves the mode. A borrow carried by a value belongs
in its type.

For example, [`List[Element].get_mut`](../standard/list.strat) takes
`mut self` and returns `Option[mut Element]`. The receiver has mode
`mut` and type `List[Element]`. The result contains a mutable borrow
of an element. Ownership needs the selected operation's result sources
to connect that borrow to the receiver.

### Implicit reads

Represent an implicit read as `Read(place)`. Use the source place type, the
enclosing generic bounds and the referenced type facts to classify the
read. The expression type records the result. Keep moves, explicit
copies and exclusive borrows distinct.

The [shared classifier](type_properties/root.strat) already implements
`read_effect`. Reading a mutable borrow reborrows it. Reading a view
copies the view and preserves its dependencies. Reading a plain value
without an array copies it. Other reads borrow storage. Applying the
rule to a result type can give the wrong answer. Reading a list can
produce a view, but reading that view copies the view.

| Consumer | Decision that remains local |
|---|---|
| [Frontend](type_checker/infer/lookup.strat) | Record whether a call result can depend on argument storage or its contents. |
| [MIR](mir/builder.strat) | Lower the classified access and preserve evaluation order. |
| [Ownership](ownership/root.strat) | Track the affected place and the live dependencies carried by the value. |
| [Prover](prover/lowering/verify.strat) | Account for the cost of an explicit copy separately from an implicit read. |
| [Specialization](specialization/root.strat) | Substitute concrete types and normalize views using the same type rules. |

Carry the classified access from MIR lowering into ownership so that
ownership need not classify it again. The generic body must be valid
under its declared bounds. An unconstrained `T` gives no guarantee of a
plain read. A specialization for `Int64` can implement the read by copying
without changing which generic bodies pass ownership checking.

Check that [reading an integer before mutating it in the same call](../integration-tests/ownership/a_plain_argument_read_before_a_mutable_borrow_of_the_same_variable_is_a_copy.strat)
still works. Also compare a generic read instantiated with an integer,
a list and a view. Verify that loading stored Core supplies every type
fact needed by the classifier.

## Places and expressions

A place identifies storage. For `items[i].field`, preserve the root,
the evaluated index, the selected indexing operation and the resolved
field. A read and an assignment can use the same form of place without
evaluating the index twice.

Remove `Operand` from Core. Assignment targets are places. The expressions
`Read(place)`, `Move(place)` and `BorrowMut(place)` specify how a place
is used. An explicit `Copy(expression)` can also copy a computed value.
Call arguments are expressions. Construct the access directly when
checking the argument so that conversions preserve its source place.

[MIR lowering](mir/builder.strat) currently tests whether a read argument
is an operand of kind `Value` when extending a temporary's lifetime.
Borrowing argument storage can extend
the lifetime of the temporary itself. A result that carries views from
the argument's contents can instead depend on their owners.

A place has one of three roots.

- `Local(binding)` identifies a local binding.
- `Static(constant or literal)` identifies static storage. A named
  constant retains its declaration identity for dependency tracking.
- `Temporary(expression)` identifies storage for a computed value.

In [a slice of a temporary field](../integration-tests/ownership/a_let_binds_a_range_of_a_field_of_a_temporary_as_a_view.strat),
`make_inventory().items[0..]` evaluates the call once. The slice keeps
the inventory alive through the binding's use. The temporary root
identifies that owner. MIR introduces a local when it needs one.

A [string literal](../integration-tests/ownership/cursors/cursor_can_view_static_string_literal.strat)
can supply a static view. The [empty list case](../integration-tests/ownership/views/returning_a_non_empty_list_literal_escapes_while_empty_list_literals_stay_static.strat)
also permits a static view. A nonempty list built at runtime has a
temporary root when a borrow needs storage.

### Place projections

Keep a place as a root and an ordered list of typed projections.
For `items[i].field`, the root is `items` and the projections are
`Index(i)` and `Field(field)`. The [MIR builder](mir/builder.strat)
evaluates projections in order. The [prover](prover/lowering/places.strat)
compares prefixes to decide whether a permitted modification covers
a more specific place. Both consumers can use the path directly.

Store the result type of each projection. For a root of type
`List[Box[UInt8]]` and a field `Box[T].value` of type `T`, indexing
produces `Box[UInt8]` and selecting `value` produces `UInt8`. Recording
these results saves consumers from repeating field substitution. The
root or preceding projection already supplies each input type.

An ordinary field projection stores the variant index when applicable,
the field index, the result type and the source origin. The input type
identifies the declaration. Keep the field name on its declaration.
[Reflection during specialization](specialization/root.strat) can read
the name while enumerating declared fields or use the tuple index for
an anonymous element.

Each field projection owns its selector origin. The enclosing expression
owns the full expression origin. In `a.b.c`, the two projections retain
`b` and `c` separately. Keep the same selector origins along record
update paths.

An assignment target can lack an enclosing value expression. The
[prover](prover/lowering/verify.strat) uses the target origin when
committing a write. Preserve the whole target origin at the assignment
when no expression owns it. In `a.b.c = x`, the target spans `a.b.c`,
the final selector spans `c` and the statement spans `a.b.c = x`.

### Indexed assignment

Represent each indexed write by the [operation](standard_library/well_known.strat)
selected for its target. Consumers must be able to distinguish the
operations without inspecting collection identities or method names.

| Source | Selected operation |
|---|---|
| `items[i] = value` on a list or array | Write to an element place. |
| `items[i].field = value` on a list | Write to the field of an element place. |
| `queue[i] = value` on a deque | Obtain a mutable element through `at_mut` and write through it. |
| `map[key] = value` | Call `assign` to insert or replace. |
| `map[key] += delta` | Read through `at` and write through `at_mut`. A missing key can panic. |
| `bits[i] = flag` on a bit set | Call `assign` to update a bit within bounds. |

Use `Assign(place, value)` for writes to storage and
`IndexAssign(receiver, index, value, callee)` for a selected setter.
An indexed place records how it obtains storage, including a resolved
`at_mut` where needed. This also covers uses of the same place outside
assignment. A resolved callee supplies its identity, instantiation and
effects to consumers. Both forms must [evaluate the index once before
the value](../integration-tests/codegen/feature/an_index_assignment_evaluates_its_index_before_its_value.strat).

### Compound assignment

The [current checker](type_checker/infer/targets.strat) recognizes a
synthetic mutable index call by its origin and resolves `at` to read the
old value. Recording only `at_mut` would lose that decision.

Store the target once in `CompoundAssign(place, operator, value)`. Record the selected
operator and how each indexed projection reads and writes. A built-in
element projection directly accesses storage. A projection implemented
by methods carries the resolved read and mutable access callees when
both are used. The setter for plain indexed assignment has a separate
role. A consumer must never infer a companion method from the receiver
type, a method name or a desugaring origin.

Verify that the body dependency traversal visits both callees in a
compound map update. Change each method independently and compare a
reload with a clean check. Check that [a call in the target executes
once](../integration-tests/codegen/feature/a_call_in_a_compound_assignment_target_runs_once.strat)
and that a missing key retains its proof obligation.

### For loops

Keep the loop pattern, clauses, body and sequential or concurrent mode
on the loop. Preserve the iteration strategy selected by the frontend.

| Strategy | Checked information |
|---|---|
| Range | Start, stop and whether the stop is inclusive |
| Elements | Collection, read or mutable access, and how to obtain the count and element |
| Cursor | Checked call to advance the cursor |

Evaluate the iterable once. Preserve the instantiation and effects of
each selected method. Include implicit calls in dependency traversal.
A cursor can consume a collection that also supports iteration by
borrowed element. The collection type alone cannot recover that choice.

For element iteration, keep the count expression, a synthetic position
binding and the element place in Core. Evaluate the count once before
the loop. The element place uses the position bound for each iteration.
An array has a constant count. A list calls its length method. Both
use built-in indexing. Other collections can use calls for both operations.

The [MIR builder](mir/builder.strat) binds the position to a loop counter.
The [prover](prover/lowering/verify.strat) binds it to a symbolic index.
Both can use the same checked expressions. Keep the borrowed collection
and access mode explicit so MIR can establish the loan without matching
a particular arrangement of temporaries and dereferences.

For cursor iteration, evaluate cursor construction once before the
loop. Use the existing place when advancing a named cursor so a second
loop can resume after a break. Store the advance as an ordinary call.

```text
Cursor(next: Expression)
```

An invariant on `Iteration` requires the expression to be a direct call with exactly one
argument of the form `BorrowMut(place)` in the cursor case. A consumer
with an `Iteration.Cursor` can narrow the argument to `BorrowMut` by
proof and read the place. The call carries the only copy of the receiver.
The checker resolves the cursor's `next` method and checks its signature.
The invariant alone cannot establish method identity.

Keep the loop explicit for the loan across the body, concurrent access
checks, the implicit termination measure and the relationship between
`visited` and the remaining elements. The [prover](prover/lowering/verify_loops.strat)
can verify the stored call directly.

### Loop termination

Store `Decreases(origin, expressions)` with a nonempty list of checked
measures. The origin belongs to the clause. A written clause keeps its
own source node even when the frontend rewrites a measure expression.

A written clause replaces the default. Otherwise the frontend records
a desugared clause at the loop when it can derive an integer distance
from a leading comparison or resolve a cursor's `remaining()` call.
Dependency traversal visits the stored expressions, including the call.

The [prover](prover/lowering/verify_loops.strat) checks written measures
even where `RunForever` is permitted. It uses a default measure only
where termination is required. The prover handles conditional permission
and proves progress. Ownership checks remain in the ownership pass.

### Reflection and checked construction

Keep [specialization](specialization/root.strat) as a Core-to-Core
transformation. The prover and MIR lowering share reflection expansion.
Represent checked construction of records, variants and refinements
with one expression.

```text
CheckedConstruct(target: Type, initializer: Initializer)

Initializer =
  | Fields(variant, fields)
  | Base(expression)
```

The result type is `Option[target]`. Evaluate the initializer once.
Ordinary construction requires proof of the invariant. Checked
construction tests the candidate at runtime and returns `None` on
failure. A target without invariants succeeds unconditionally.

Keep the target generic until substitution determines its declaration.
A generic target gives no guarantee of success. For a concrete target,
derive the invariant call, substitution and effects from the loaded
declaration in one shared operation. Omit the predicate from the
expression. A proof-only invariant cannot serve as a runtime check.

Record the dependency on the concrete type even when it has no
invariant. Adding an invariant must invalidate the specialization.
Use the same operation for implicit call edges and lowering. Check
both initializer forms against a clean build after an invariant edit.

### Reflective iteration

Represent `ForVariants` and `ForFields` as statements. Each runs a block.
A reflective initializer supplies one expression for each field of a
checked construction. Share `FieldIteration` between the statement and
initializer. It binds the field and its type parameter, records the
enclosing variant when applicable and owns the loop clauses. The
enclosing statement or construction supplies the subject type.

[Specialization](specialization/root.strat) enumerates the same fields
in declaration order for both forms. Preserve early exits from each
initializer and the clauses used to prove progress in the
[binary decoder](../standard/binary.strat). Remove `MemberAction` and
the expression statement around `ForMembers`.

### Structural operations

[Structural operations](../GUIDE.md) have language-defined semantics
for primitives, user-defined types and bounded generic parameters.
The [checker](type_checker/infer.strat) verifies a bound and records
the subject type. It selects no user implementation. Today it rewrites
a structural `a <= b` into a comparison call, a pattern test for
`Ordering.Greater` and a negation. Scalar comparisons already use a
comparison expression.

Remove structural operations from Core callees. Use these expression
forms.

```text
Compare(operator, subject, left, right)
ThreeWayCompare(subject, left, right)
Hash(subject, value, hasher)
Encode(subject, value)
```

Keep the written comparison and the resolved operand type in Core.
Preserve the scalar or structural semantics selected by the frontend. In particular, floating-point `<=` cannot generally be
implemented by negating `>`. Distinguish a Boolean comparison from a
three-way comparison returning `Ordering`. Give hashing its value and
hasher operands and proof-only encoding its value operand. Ordinary
named functions retain their call semantics.

The [prover](prover/lowering/verify_calls.strat) needs the operation's
meaning and cost. The [dependency traversal](operations/root.strat)
must still account for helper calls such as map equality and hasher
writes, including those reached through fields. Preserve operand
evaluation order and borrowing. MIR can lower an operation to a call
when its implementation needs one.

### Calls

Represent dispatch explicitly.

```text
Callee =
  | Direct(target, substitution)
  | Capability(operation, substitution)
  | Indirect(expression)
```

A direct call identifies a statically selected callable definition.
Restrict its target to the ID variants that support direct calls,
including theorems in proof contexts. A capability call identifies the
operation by `DefinitionId.Operation`. The active provider supplies its
implementation. An indirect call evaluates a function value. Keep
dispatch slots in lowering.

Store the solved substitution at each direct or capability call. Each
binding identifies its generic parameter and supplies a type or a
capability set of the appropriate kind. In `List[Int64].zip[String]`,
the substitution binds `List.Element` to `Int64` and `zip.Other` to
`String`. Consumers can apply the substitution without reconstructing
bindings from the declaration. Use a deterministic order for storage
so the order of constraint solving cannot affect incremental reuse.

### Argument labels

[Strat](../GUIDE.md) requires arguments in parameter order. The frontend
checks a written label against the parameter at that position. Keep
argument labels in syntax. Omit `ArgumentBinding` from Core calls.
Preserve the dependency on parameter names so a rename rechecks
labeled calls even when the function type stays the same. Keep the
receiver and call origin available independently of argument labels.

Remove `ArgumentBinding` from constructor fields and field patterns too.
Keep labels and shorthand in syntax. Store initializers in source order
with their resolved field indices. In `Rectangle(height: f(), width: g())`,
evaluate `f` before `g` even if the declaration lists `width` first.
Each field pattern retains its field index and nested pattern, including
any local bindings.

### Call effects

Store the resolved capability requirements on each call. Apply the
callee's substitution and preserve any conditions on the requirements.
The [dependency traversal](pipeline/frontend_database.strat)
reads these requirements, [MIR lowering](mir/builder.strat) carries them
forward and the [prover](prover/lowering/analysis.strat) applies the
enclosing scope's substitution. A requirement can still refer to a
capability parameter of the enclosing function.

### Result sources during MIR lowering

Derive result sources once when lowering a call to MIR.
Core retains the declared `views` and `modifies` clauses, checked argument
accesses, types, bounds and substitution. A named call needs its callee's
declaration. An indirect call supplies a function type. Include any
required declarations and type facts in the lowering batch.

Compute sources before [lowering arguments](mir/builder.strat). Their
lifetimes depend on whether the result can borrow a temporary's storage
or carry views from its contents. A result that cannot carry borrows
needs no sources. Preserve the difference between `views nothing` and
an omitted clause. The default for an indirect call also considers
the closure environment. Store the result on the MIR call.

The [ownership pass](ownership/root.strat) also consults the callee's
contract for permitted writes, whether formal parameters may carry views,
the declared result structure and mutation of captures. Keep those
lookups for this refactor. Ownership also needs type shapes, properties
and bounds for moves, drops and nested borrows. Defer making ownership
independent of Core to the MIR redesign.
Keep flow-sensitive loan transfers in ownership. Preserve the distinction
between declared projections and inferred sources for exclusive borrows
until their equivalence has been established.

Verify that changing only a callee's `views` or `modifies` clause refreshes
the caller's MIR and ownership result even when its Core body is unchanged.

### Invalidation of type arguments

Use the solved substitution to find dependencies on type arguments.
An explicit argument and an inferred argument that resolve to the same
type can share that representation. Recheck from source to recover
the constraints the programmer imposed. Resolution records any additional
dependencies introduced by explicit arguments.

Test two successive edits with no expected type on the call result.
Start with `identity(source())` where `source` returns `Int64`. First
change the call to `identity[Int64](source())`. The substitution stays
the same. Then change the return type of `source` to `Bool`. The caller
must now report a mismatch. Reversing the first edit in a separate
test must let the caller infer `Bool`. Compare each incremental result
with a clean check. Also test a named type argument whose visibility
changes while its declaration identity stays the same.

### Intrinsics

Defer the intrinsic migration, declaration syntax and signature validation
to a separate pass. The following design describes the intended boundary
for calls. The frontend rebuild can proceed with existing intrinsic
declarations and checks.

Represent buffer operations, specification models, runtime services
and integer properties as functions. The implementation belongs to
the definition.

```text
FunctionBody = Written(Block) | Intrinsic(Intrinsic)
```

A direct call references the function ID and its instantiation. The
function owns the parameters, result, effects, costs and contract.
The prover and code generator can inspect the body when an operation
requires special semantics. Structural operations and scalar operators
retain their expression forms.

Today the compiler [constructs signatures](core/intrinsic_signatures.strat)
and the standard library [declares contracts](../standard/intrinsic_contracts.strat)
on separate functions with `todo` bodies. The [prover](prover/lowering/verify_calls.strat)
looks up a second definition and constructs another substitution.
With one declaration, a change to a contract invalidates proofs through
the ordinary call dependency. The intrinsic body identifies which
implementation the compiler supplies.

Declare these functions in `standard.intrinsic`. Move their contracts
onto the declarations. Replace the [resolver's synthetic function
entries](type_checker/resolve.strat) for these functions with ordinary
source declarations. Keep the [existing module restriction](type_checker/resolve/lookup.strat).
Builtin types and bounds are a separate concern.

Propose identifying each implementation by its existing [qualified
path](standard_library/intrinsic.strat). Accept an intrinsic body only
for a recognized function in the standard library's intrinsic module.
Reject unknown operations and incompatible declarations before publishing
Core. Check the arity, type relationships, passing modes and required
effects against the implementation. Use native binding metadata where
available. Keep the standard library as the single source of callable
signatures.

Leave surface syntax to the intrinsic migration. The module name
`intrinsic` already occurs in imports and qualified calls.

## Definitions

Give functions, theorems and test providers distinct variants of
`Definition`. Each has its own identity and source origin. The following
sketch shows the information specific to each [declaration](syntax/root.strat).

```text
Function(kind, generics, parameters, result, effects, contract, body)
Theorem(generics, parameters, contract, body)
TestProvider(provided, runner, uses, body)
```

A theorem introduces parameters and proof obligations. Its body proves
the contract. Only a function has a `FunctionKind`. A test provider
introduces a runner binding and supplies a nonempty set of capabilities.
Preserve the runner's checked type, including the capabilities it forwards.
A consumer can call the runner without reconstructing the [synthetic
function signature](type_checker/elaborator.strat) used today.

### Functions

A function declaration is a `Function` variant of `Definition`. It owns
its generic binders, receiver information, parameters, result type,
effects, contract and body. Derive a function type when a declaration
becomes a value. Remove the parallel `Signature` representation.

Use composition to share the rules for parameters.

```text
ParameterType(mode, type, is_proof)
Parameter(binding, parameter_type)
LambdaParameter(pattern, parameter_type)
FunctionType(parameters: List[ParameterType], result, effects)
```

A declaration keeps each binding with its parameter type. A callback
contract belongs with the parameter that introduces it. A function
type needs no bindings. The [language](../GUIDE.md) allows names in
function types so clauses can refer to parameters. Resolve those
references to positions. Names do not participate in type equality.

Direct calls take the parameter type from each declared parameter.
Indirect calls take it from the function type. Both pass the same
`ParameterType` to argument checking. A direct call can check a label
against the binding without constructing a function type. A call
argument supplies an expression.

A named function parameter introduces a single binding. Only a
`LambdaParameter` accepts a pattern. Check the whole pattern against
one `ParameterType`. The [exhaustiveness check](compilation/exhaustiveness.strat)
must establish that every possible input matches. For example,
[`Circle(size) | Square(size)`](../integration-tests/codegen/runs/lambda_parameter_or_pattern_binds_payload_across_variants.strat)
covers every input of a sum with exactly those two variants. Adding
another variant requires checking the pattern again.

Canonicalize the sets of modified and viewed paths once. Preserve the
distinction between an omitted `views` clause and `views nothing`.

An inferred function type should preserve value conditions on capabilities.
If `divide` declares `uses Panic unless y != 0`, then after
`let f = divide` the prover should be able to discharge the requirement
at `f(x, y)` by proving `y != 0`. A caller whose only guarantee is an
explicit function type with unconditional `uses Panic` must allow for
that effect.

[Function type construction](core/types.strat) currently drops value
conditions. Fix that behavior in a separate compiler change. The
[existing regression test](../integration-tests/capabilities/capabilities.not_available-panic_function_value_of_value_conditional_panic_function_requires_panic.strat)
passes an unconstrained argument. Also test an argument that provably
satisfies the condition to distinguish preservation from unconditional
capability checking.

### Local bindings

```text
LocalId(index: UInt64)
Binding(id: LocalId, name: Option[String], origin: Origin)
```

Allocate local IDs within the enclosing definition, including its
nested lambdas. Keep each binding at its declaration. Core has no
binding table. A local place or capture refers to the binding by ID.
A capture retains the outer ID. Shadowing introduces a fresh ID.
Alternatives that bind the same variable for one match arm share an
ID and retain their individual source origins.

Keep a source name only when one exists. A generated loop position
has a fresh ID, no name and the loop's desugared origin. An unnamed
callback parameter has a written origin. Name absence alone says
nothing about how a binding was introduced or whether it is mutable.

Give `self` an ordinary local ID. The receiver declaration owns the
binding. A type invariant that introduces `self` owns its own binding.
A lambda that captures `self` keeps the enclosing receiver's ID.
Receiver checks in contracts and invariants use that identity.

MIR lowering records the receiver's MIR local when lowering its
declaration. Ownership uses that local to enforce capability boundaries.
Code generation can access it directly. A temporary introduced only
in MIR needs no Core ID.

MIR lowering and the prover can retain a binding's name and origin in
their existing local scopes for diagnostics.

### Reflection bindings

Use definition-local IDs for reflected members. Keep the source node
on the binding for diagnostics. A reflected member denotes a field or
variant during specialization and has no runtime storage.

```text
MemberId = Field(index: UInt64) | Variant(index: UInt64)
```

Both kinds support `name` and `index`. A reflected field projection
requires `MemberId.Field`. A variant match, a variant's field count
and the enclosing variant of a field loop require `MemberId.Variant`.
Nested loops bind distinct IDs even when they reuse a name. Each
expansion of a loop body uses the current member for that binding.

Keep `field.Type` in the generic parameter namespace. Give reflected
type parameters declaration-local slots during resolution. Type
substitution uses the owner's ID and the slot. Source offsets and syntax
node numbers play no role in either identity.

An array's `elements.get(value)` denotes a view of the entire array.
It needs no field binding. Lower it to a full range projection once
the array type is known. Use the projection's own origin and allocate
generated expression IDs independently of member IDs.

### Lambda captures

Resolve capture access once while checking the generic body. Preserve
that decision through specialization. Substituting a callback type for a
generic parameter can change which operations the concrete type supports.

| Access | Meaning |
|---|---|
| `Read` | The lambda has read-only access. |
| `Modifies` | The lambda has permission to modify the binding but has no potential write to it or callback mutation to forward. |
| `Forward` | The capture can pass mutation through to a callback's environment while leaving the binding unchanged. |
| `Written` | The lambda or a nested lambda may write the binding, including through a mutable argument. |

The [prover](prover/lowering/verify_calls.strat) uses potential writes
across sibling callbacks to determine which values can change.
[Ownership](ownership_kernel/kernel.strat) distinguishes invoking a
captured callback from modifying the binding that holds it.

### Receivers and generic parameters

Use one choice for the relationship between a function and its owner.

```text
FunctionKind =
  | Free
  | Static(owner: DefinitionId.Type)
  | Method(owner: DefinitionId.Type, receiver: Receiver)
```

Of these function kinds, only `Method` can bind `self`. Its receiver carries the passing mode and
checked type, including any variant restriction. Ordinary parameters
exclude the receiver. Resolve references to `self` in contracts separately
from references to ordinary parameter positions.

A [qualified method call](../integration-tests/inference/modes/qualified_method_call_accepts_mut_prefixed_call_as_receiver.strat)
supplies the receiver as its first argument. When deriving the function
type of an unbound method value, include the receiver as the first input.
For example, [`Counter.reset`](../integration-tests/inference/methods/private_mut_self_method_is_first_class_function_value.strat)
has type `fn(mut Counter)`. Preserve receiver references when translating
effect clauses to positions in that type.

Use lexical scope for type parameters. In
[`List[Element].zip[Other]`](../standard/list.strat), the type declaration
owns `Element` and the method owns `Other`. The method refers to the
type's parameter by declaration identity and position. A different
spelling such as `List[E]` gives the same parameter a local name during
resolution. Preserve the written name and origin for diagnostics.

Keep the owner reference with the method. Attach additional bounds to
that method, keyed by the parameter they constrain. For example,
`List[Element: Equal].contains` requires equality only for that method.
An associated function such as `List[Element].with_capacity` also sees
the owner's parameters even though it has no receiver.

For `xs.zip(ys)` with `xs: List[Int64]` and `ys: List[String]`, the
receiver fixes `List.Element` to `Int64` and the argument fixes
`zip.Other` to `String`. Scope substitutions to each use so a second
call on a different list cannot change the first. Record the dependency
on the owner and its bounds. Neither lookup nor substitution requires
a concatenated parameter list or an `owner_arity` split.

### Capabilities and implementations

Use a flat [Core program](core/program.strat). Keep the nesting in
[syntax](syntax/root.strat) and express ownership in Core with references
between definitions. Each of the following has its own `DefinitionId`.

| Definition | Information it owns |
|---|---|
| Capability | Its declaration and any system provider |
| Capability operation | Its capability, parameters, result, effects and contract |
| Capability implementation | The capability, implementing type, bounds and effects |
| Implementation method | Its implementation, corresponding operation, contract substitution and body |
| Helper | Its implementation and ordinary function declaration and body |

The [existing identity scheme](core/identity.strat) can derive a member's
ID from its owner and name. The result is a single key. A call identifies
its operation directly. The [code generator](codegen/lowering/generated.strat)
can assign dispatch slots when it needs a layout. Changing declaration
order must never redirect a stored call to another operation.

State the lookup guarantee over references in a checked program. Each
definition reference must resolve to exactly one definition of the
expected kind. A partial load must include the targets a pass requires
before it runs. An arbitrary ID or a reference to an unloaded body cannot
justify a total lookup in a partial map.

Store the owner ID on each member. Derive the reverse index from these
references. [Implementation validation](type_checker/validation.strat)
and [monitor checks](type_checker/infer/capabilities.strat) need the
complete set of operations. An index over only the loaded definitions
cannot establish completeness. Include the membership query in the
batch budget and track changes to the set, including new members.

Check that each implementation provides exactly one method per required
operation and that the operation belongs to the implemented capability.
Keep helper methods outside that correspondence. Distinguish ownership
from dependency edges.
The [prover](prover/call_edges.strat) can depend on one operation's
contract. Editing an implementation body should preserve proofs that
depend only on the unchanged contract. Adding a required operation must
recheck every affected implementation.

## Work assigned separately

The separate hole and mathematical collection changes own these language
decisions. The Core rebuild consumes their results.

### Explicit holes

An expression `todo` requires an expected type. A binding annotation,
a declared return type or a known parameter type can supply it. In
`let n: UInt8 = todo`, store a `Todo` expression of type `UInt8` with
its source origin so tooling can report the goal.

Reject `var x = todo` at the initializer. Later uses cannot determine
a local's type. Report the missing type at the hole and keep checking
independent expressions for errors. Publish no successful Core definition
with an unresolved type or operation. Inference variables and error
recovery stay in the checker.

The [untyped operations test](../integration-tests/inference/holes/hole_operations_check.strat)
currently accepts this initializer. Cover the rejection directly and
retain tests of operations on typed holes. In the
[literal regression test](../integration-tests/codegen/feature/a_literal_joined_with_an_unreached_todo_keeps_its_integer_type.strat),
use `same(n, todo)` so the first argument supplies the expected type.
Keep the check that the other branch returns the original integer.

### Type declarations

Remove `type Foo = todo` and the corresponding `TypeTodo` syntax and
`TodoType` shape. An API can start with `type Foo()` or an opaque
empty record to keep construction private to its module. An empty
record is a complete type. Its presence alone permits a release build.

The [standard library](../standard/specification.strat) currently uses
type holes for `Sequence`, `FiniteSet` and `FiniteMap`. Preserve their
mathematical semantics through their existing well-known identities.
Before changing their declarations, verify that distinct logical values
remain distinguishable and that type arguments retain their role in
strict positivity. The [type property analysis](type_properties/root.strat)
currently treats each argument of a type hole as an indirect occurrence.
An empty record has no fields from which to derive that fact.
