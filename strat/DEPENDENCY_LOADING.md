# Loading dependencies for incremental compilation

This is a design in progress. The first question is how much information
the compiler needs to check a new call.

## Goal

Prepare the inputs for inference once. A small edit should cost roughly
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

## Inference boundary

When inference starts, every dependency fact it may consult must already
be in memory. Inference can discover the receiver of a call as it checks
an expression. It cannot request more rows or restart after a lookup.
A failed lookup must have the same meaning as it would in a clean check.

## Exploring separate storage for signatures and bodies

Store each function signature once, keyed by definition identity within
its package version. Store its body separately. Inference and later passes
read the same signature. A body can refer to its signature by identity.

One possible loading strategy is to prepare all signatures, type
definitions and other facts available to inference in the active packages.
Then inference can check `identity(foo()).baz()` by inferring the type
argument of `identity` and looking up `baz` on the resulting type in
memory. The database never performs generic substitution. After inference,
the typed call identifies the callee for passes that need its body.

This still loads data in proportion to the size of the active packages.
Its viability depends on the size and decoding cost of those facts and
whether independent checks can share them. The first question is whether
any inference rule needs to inspect a dependency's function body. Check
constants, type invariants and capability implementations separately.

## Proposed pipeline with selective loading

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
The design still needs to establish which facts resolution itself needs.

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

### 2. Which lookups can resolution describe before inference?

| Expression | Question |
|---|---|
| `foo(x).baz()` | If `foo[T](x: T)` returns `T`, when is the substitution for `T` known? Can the expected result type constrain it? |
| `foo().field.bar()` | Which field and type argument information identifies the receiver of `bar`? |
| `(if condition { foo() } else { baz() }).bar()` | Can the compiler determine the common type before checking both branches? |
| A receiver refined by a pattern | Which facts from the enclosing branch affect member lookup? |
| Operators, indexing, interpolation and `provide` | Which implicit calls and capability implementations can the compiler identify from syntax? |

### 3. Which facts must be available to the query?

How does resolution find a newly named `foo` without loading every
declaration? How can the query follow a return type through a declaration
edited in the same batch, including mutually dependent declarations?
Which facts can the database index without duplicating type inference
or storing a second representation of Core?

### 4. What happens when the next lookup depends on inference?

Can one query return a bounded set of candidates in these cases?
What bounds that set for common method names? How do we distinguish a
missing member from an incomplete set of inputs? The answer must preserve
diagnostics and keep inference independent of database access.

### 5. How do we evaluate the design?

Compare a clean check with an incremental check after adding a call,
changing a return type and removing a method. Check inferred Core,
diagnostic codes and locations, and which results the next edit invalidates.
Measure statements, rows, bytes decoded and elapsed time separately.
Include a warm no-op, a small edit against the standard library and many
independent programs sharing one standard library. Which immutable facts
could live for the lifetime of a worker?
