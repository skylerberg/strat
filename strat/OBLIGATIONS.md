# Selecting inputs for inference

Keep one type checker. Resolution can identify the source of a receiver,
even when it cannot identify the receiver's type. Inference already knows
how to instantiate that source, check visibility, and select evidence.
A second type propagation pass would have to reproduce those decisions.

The first architectural change should separate **finding a method
declaration** from **selecting its implementation**. Index inherent
members by owner and name. Index trait members by declaring trait and
name. A trait implementation supplies evidence and method bodies. Its
methods need no independent entry in the name search.

## Evidence from the compiler build

I compared two databases on liquid. Both compilers checked the driver
without proofs against [the same checkout](https://github.com/skylerberg/strat/tree/4cbe5d360).
The baseline compiler came from that checkout. The [experimental compiler](https://github.com/skylerberg/strat/tree/6345ee0f6)
failed during evaluation. Its completed resolution and interface rows
supply the inputs below. Only the baseline supplies checked MIR.

The two snapshots have identical source bytes for 590 files. All 27,975
definition IDs match on kind, file, container, inherent owner, implementation
head and trait. The compilers hash some declarations differently. The
comparison joins by ID within this one package graph.

For each of the 24,447 definitions with checked baseline MIR, take its
distinct member names from experimental resolution. There are 82,658
definition and name pairs. Of those, 40,523 have no provider under that
name. Resolution records field and module selections too. An unmatched
name alone says nothing about validity.

The following counts sum the size of the provider set for each pair.
They measure the candidate space of a join on spelling alone. The draft
deduplicates names across roots, so these are neither SQL row counts
from a trace nor measured speedups.

| Provider kind | Declarations | Potential pairs |
|---|---:|---:|
| Implementation member | 3,752 | 1,238,363 |
| Inherent method or constant | 3,182 | 248,937 |
| Trait member | 289 | 13,712 |
| Capability member | 114 | 3,293 |

Every implementation member had a same-name declaration in its
implemented trait. For example, the name `equal` matched 722 implementation
members, one trait member and one inherent member. Removing implementation
members from the initial search cuts the candidate space from 1,504,305
to 265,942 pairs. It leaves every implementation available through evidence.
[MethodCode.instantiate](type_checker/interface/impls.strat) already
distinguishes an override, a provided body and tuple synthesis.

### How far can resolution get?

Intersect each checked definition's member names with the names of
inherent members referenced by its baseline MIR. Classify each resulting
consumer and member pair by the first place the member's owner appears.

| First matching owner | Pairs |
|---|---:|
| Consumer's own receiver head | 2,588 |
| Direct header or body binding | 16,334 |
| Consumer's other interface inputs | 0 |
| Interface input of a directly bound definition | 4,455 |
| None of the above | 1,113 |

This is a retrospective coverage test. A reference can occur elsewhere
in the definition. The table does not establish a receiver at a particular
call site. For example, a function with two parameters of different types
can mention both owners and call a method of only one. A per-definition
set loses that distinction. The 1,113 residual pairs also rule out
treating one signature hop as a complete selection algorithm.

### Two different missing inputs

In [hashing.strat](../standard/core/hashing.strat), `Hasher.finish` calls
`hash_of_state`. The latter calls `widening_multiply`, then `plus`, then
`modulo_prime` on the result. The declared result of `widening_multiply`
is `DoubleWord`. The signature of `DoubleWord.plus` returns `DoubleWord`.

The [draft selector](https://github.com/skylerberg/strat/blob/6345ee0f6/strat/database/store.strat#L2406)
closes bindings before following member names. Starting with the 19,543
nonstandard declarations, the binding closure contains 19,877 IDs.
Following names through pending providers reaches `Hasher.finish`, but
that step never follows its body binding to `hash_of_state`. The resulting
7,564 names omit `modulo_prime`. Both calls appear in baseline MIR.
Starting from just `List.reserve`, the same rules expand 11 initial names
to 1,950 names and 4,070 providers before filtering by receiver. The
algorithm both misses real dependencies and admits unrelated candidates.

A [CI failure](https://github.com/skylerberg/strat/actions/runs/50002558111/job/154132260851)
has a different cause. The missing signature ID identifies
`standard.list.List.from_storage`. [Literal construction](type_checker/infer/form_literals.strat)
emits this call. Of 2,545 checked definitions referencing this method,
2,523 have no `from_storage` member use. The rule that constructs a list
must also supply its direct target. Resolving more source names cannot
recover a compiler-generated call. Apply the same rule to interpolation,
pattern equality and [loop elaboration](type_checker/infer/loops.strat).
Where the chosen lowering depends on type, retain the alternatives for
that construct until the choice is known.

## Who knows the subject?

| Expression or obligation | Earliest useful fact | Remaining decision |
|---|---|---|
| Inherent `self.capacity()` | The enclosing method gives the owner. | Check visibility and receiver mode. Trait `Self` can remain abstract. |
| `counter.read()` | [Resolution](type_checker/resolve/resolution.strat) identifies the local binder by node ID. | An annotation supplies its type. Otherwise use the initializer's inferred type. |
| `box.value.display()` | The selected record gives the field's declared type. | Substitute the record arguments before looking up `display`. |
| `members.map(fn(member) { … }).join("+")` | The [package fingerprint](pipeline/frontend_database.strat) binds `members`. | The callback input comes from the instantiated signature. Its output contributes to the type of the next receiver. |
| `items[i]` and iteration | Syntax identifies the operation. | The [index implementation](../standard/list/list.strat) relates the element output to a receiver argument. Iteration can use a cursor or indexed access. |
| `item.scale(count).scale(ratio)` | The parameter has two bounds on the same trait. | [Argument types distinguish the two bounds](probes/inference.tests.strat#L9224). |
| An arithmetic result used as a receiver | The operator identifies the trait. | [Subtracting a duration or an instant from an instant](../standard/time/time.strat) produces different result types. |
| Views, variant unions and tuples | The outer type describes a possible forwarding or synthesis rule. | [Evidence selection](type_checker/interface/impls.strat) checks modes, forwarding conditions and element obligations. |

[Lambda checking](type_checker/infer/lambdas.strat) uses an expected
function type. The [solver](type_checker/infer/solver.strat) can defer a
goal until the subject or input arguments become known. A forward walk
through syntax cannot decide every receiver. Keep local provenance in
the resolved body for the lifetime of that body. Only cross-definition
facts need persistent dependency rows.

### What the name index can safely omit

The 3,752 implementation members split into overrides and implementations
of required methods. Check each against the declaration on the implemented
trait at definition time. For a call, first resolve the declaration, then
select the body through the evidence. Retain dependencies on the trait
declaration even when a particular body overrides it.

Removing the implementation providers alone still leaves 1,405 potential
providers in the `List.reserve` experiment. This is why filtering the
existing name traversal cannot finish the design.

## One obligation model

Use [TypeBound](type_checker/types/types.strat) for a subject and a trait
reference. Preserve the owner and slot of every parameter in a rule.
Keep the application scope with the obligation. Distinguish inputs from
outputs using the trait declaration.

| Rule owner | Premise | Consequence |
|---|---|---|
| Trait | `Ordered[S]` | `Equal[S]` |
| Implementation | `Ready[Box[T]]` matches `Ready[Box[Shape]]` | `Tagged[Shape]` |
| Trait output | A selected bound determines an output with declared bounds. | Substitute the output and propagate its bounds. |
| Derived implementation | A derived field operation requires evidence. | Apply the operation to the instantiated field type. |

The notation puts the subject first. A supertrait follows from the trait
itself. A generic implementation's premises become necessary only for
that matching candidate. The caller's scope governs nested bounds.
Preserve [the compiler's rules for syntax and forwarded evidence](type_checker/interface/impls.strat).
Failed probes must not publish successful evidence. Changes to candidate
membership can still invalidate a previous selection.

The draft's two edge tags preserve only the target trait. They lose
which argument supplies a bound. For `Pair[A, B]`, moving a bound from
`A` to `B` can leave the same target ID. Keep the parameterized rule
in its authoritative signature. A secondary index may locate that rule
without reproducing substitution logic.

The 3,004 implementations occupy 2,962 distinct receiver-head and
trait pairs. Thirteen pairs have multiple implementations. For example,
[HTML interpolation](../standard/html/html.strat) has eight `From`
implementations. The head and trait select a bucket. Input arguments
distinguish matches. Output arguments cannot disambiguate overlapping
implementations. The [coherence tests](probes/interface.tests.strat#L895)
and [matching code](type_checker/interface/impls.strat#L683) specify this
more precisely than the shorthand in the guide.

## Selection and its cost

Separate the program already checked from the source currently changing.
For a clean definition, follow the selected targets published by its
producer. For a changed body, the old edges describe invalidation and
cannot predict a newly introduced call. References in the new source
and rules for its syntax establish the initial inputs.

A useful comparison is [Unison's stored references](https://www.unison-lang.org/docs/the-big-idea/).
They identify dependencies once a definition has been resolved. They
do not solve selection for an edited expression. The distinction between
candidate selection and fulfilling nested requirements also appears in
[Rust's account of trait resolution](https://rustc-dev-guide.rust-lang.org/traits/resolution.html).
Strat already has a solver for the latter.

For example, adding an inherent method can change a previously successful
trait call. The producer must retain the receiver and name key that can
change selection. Similarly, an import or a competing trait declaration
can introduce ambiguity. These are dependencies on language-defined
lookup sets. A list of rejected solver probes would both overstate and
miss dependencies. Reverse invalidation should use the same keys as
forward selection.

The following bounds describe a design target. They count logical
entries before deduplication. A B-tree seek adds logarithmic cost in
the size of the index. A sort of K entries adds O(K log K) work.
Substitution, unification, payload decoding and proof search have
separate costs.

| Operation | Key and intermediate cardinality |
|---|---|
| Propagate changes | Seed changed definition IDs. Visit each distinct (package, definition, change kind) once. Examine its indexed reverse edges once per change kind. Carrying a root ID instead can produce R × V rows on a shared suffix of V vertices reached from R roots. |
| Select stored inputs | Deduplicate by active definition and required artifact. For V selected keys and E outgoing rows, process V keys and E rows. A distinct projection after a many-to-many join cannot establish this bound. |
| Find an inherent member | Seek one (owner, name, member kind) range per distinct lookup. Charge every row in that range, including hidden or duplicate candidates. |
| Find a trait member | Intersect the receiver's indexed implementations with applicable member declarations and lexical bounds. Charge the lengths of both lists if using a merge. A global list of implementors of a name has no receiver-local bound. |
| Match evidence | For each distinct scoped obligation, inspect its head and trait bucket. Charge all candidates, successful and failed substitutions, and every instantiated prerequisite. Different instantiations can multiply work even on a small declaration graph. |
| Publish dependencies | For each changed relation compare old and new targets once. Charge both input lengths and write the symmetric difference. An unchanged relation must bypass staging. A comparison after serialization still incurs publication work. |

A bound on distinct obligations also needs a termination argument.
Deduplication stops an exact cycle. It cannot bound a chain that grows
a type argument on every step. Keep [output bound closure](type_checker/interface/properties.strat)
and cycle checks in the language implementation. Any proposed database
recursion over instantiated obligations must establish its own finite
domain before adoption.

### Database execution

[SQLite recursive queries](https://www.sqlite.org/lang_with.html) can
follow a single known key through indexed rows. Each recursive term
sees one dequeued row and can reference the recursive table only once.
A join of two independently growing sets of facts does not fit that
model directly. This limitation alone gives no reason to replace SQLite.

In the cold snapshot, an isolated plan for the draft's nested lookup
step searched the reverse index on name, role, package and pending ID.
For each reached name the latter two filters contained 17 packages and
27,975 pending IDs. That creates a potential product of 475,575 probes
per name even though the entire database has 7,337 provider rows.
The plan alone does not measure the actual probe count.
[SQLite's nested scans](https://www.sqlite.org/eqp.html)
explain why an indexed search can still do excessive work.

An engine with [access to accumulated recursive results](https://duckdb.org/2025/05/23/using-key)
can express more joins. It still needs correct subjects, bounded
candidate sets and a termination argument. Changing engines first would
leave the main semantic problem intact.

## Recommended experiment

1. Keep the current solver as the sole authority on type and evidence
   selection. In the compiler's existing elaboration and inference paths,
   classify each lookup by the earliest point its owner and input arguments
   become known. Record the origin, candidate count and selected target
   for the experiment only. Include negative and ambiguous probes.
2. Emit direct dependencies for language constructs that generate calls.
   Share the target descriptor with the code that builds the call. Separate
   declaration lookup from implementation selection. Remove the draft's
   recursive expansion through same-name implementation bodies.
3. On identical cold and edited programs, compare predicted candidates
   with the solver's actual decisions at each site. Include an edit
   introducing a new call, a changed return type, a new competing trait,
   a removed import, swapped parameter bounds, and a change to an output
   type. Check diagnostics as well as selected bodies. A missing candidate
   is a correctness failure. Report excess candidates and all intermediate
   cardinalities separately.
4. Require a finite, explicit input relation for every remaining class
   before committing to a storage design. A fixed number of SQL statements
   cannot conceal per-site lookups in a callback or repeated scans of
   earlier results. Keep the solver's inputs closed throughout a pass.

The open question is whether sites whose subjects depend on inference
admit a small, statically selected set of candidate signatures. If they
do, pass that set to inference and publish only its semantic decisions.
If they do not, isolate the smallest failing programs before considering
explicit qualification, additional annotations or a different database
execution model. This study establishes neither a need for a language
restriction nor a constant statement bound for those sites.

## Reproducing the measurements

Use separate fresh databases for the two compiler revisions above,
the same source checkout and standard library, and the command
`strat check --skip-proofs -C strat/driver`. Keep the experimental
database after the failed evaluation. Verify file contents and declaration
identity before comparing. Package row IDs are local to a database.

The counts use [the experimental role codes](https://github.com/skylerberg/strat/blob/6345ee0f6/strat/database/schema.strat).
Count distinct consumer and target pairs within each role. Group role 28
by target name and classify the declaring member by owner or container
kind. Multiply each group's size by the count of role 27 consumers
with checked baseline MIR for that name. For the owner coverage table,
intersect these pairs with baseline role 13 on consumer and member ID.
Use roles 8 and 10 for bindings and role 1 for interface inputs.

For the name traversal, seed all nonstandard declarations, excluding
implicit standard roots to isolate the relation. Close roles 8 and 10,
project role 27, then follow role 28 backwards and role 27 forwards until
no new name appears. Every definition in the cold snapshot was pending.
Repeat with only `List.reserve` as the seed. To measure the effect of
excluding implementation members, omit them at each reverse lookup and
from the final provider set. This measures the two
relations in isolation. It does not count payloads materialized by the
full compiler.
