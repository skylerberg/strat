# Selecting inference inputs after an edit

**One batch can fetch the stored closure of any number of known roots.
The current dependency rows cannot guarantee that all new roots become
known within one extra batch.** Even a body edit that leaves every other
declaration untouched can require more information. The missing facts in
the counterexample below belong to existing interfaces. No language
change is needed to express them.

This is the design record for the database rewrite. The investigation
uses Strat at `138a1ddce`. It builds on the
[semantic input audit](https://github.com/skylerberg/strat/pull/2742)
and [analysis of inferred receivers and constants](https://github.com/skylerberg/strat/pull/2745).
The [draft implementation](https://github.com/skylerberg/strat/pull/2695)
is an experiment. Its selection algorithms do not establish these bounds.

## The invariant

Fix the active package versions, language rules and build configuration,
or include changes to those inputs in the change set. Each semantic
result belongs to a producer and a definition. A consumer depends on
the particular result it uses, such as a signature, a lookup in a scope,
an evaluated value or an executable body.

An edit can change an existing consumer's result only if its source
changed or one of its inputs changed. Outside the affected closure, every
consumer retains its result and its outgoing relationships. This property
requires a complete model of inputs. In particular, adding a provider can
affect a lookup that previously failed or selected another provider.
An edge to the old winner alone cannot explain that change.

A newly inserted implementation has no old reverse edges. Its producer
must identify the scoped lookup keys it can change. Invalidation matches
those keys against previous consumers. Removal needs the old keys. A move
or rename needs both. Include changes to visibility, imports, coherence
and implicit language operations. Preserve the association between a
subject, trait and input arguments. Independent references to a type and
a trait in the same body do not establish an obligation.

Use three sets for each pass.

| Set | How the database determines membership |
|---|---|
| Changed | Compare file identities and hashes, parse changed files and compare definitions. Include deletions and changed semantic inputs from earlier producers. |
| Affected | Start with changed owners and consumers of changed keys. Follow the relevant reverse edges of the previous program. Propagate changes according to the result each edge consumes. |
| Required | Follow current forward requirements from selected work. Reuse valid results of unaffected owners. A required provider's other consumers acquire no work merely because it was loaded. |

These sets serve different purposes. A changed body can require an
unchanged signature of its own. An affected consumer whose result stays
equal can end propagation of that result. A signature consumer needs no
callee body merely to type check a call.

## Pass boundaries

1. **Select work before constructing frontend inputs.** Compute the
   affected sets while old keys and edges are still available. An empty
   selection returns counts without reconstructing declarations.
2. **Resolve the selected source.** Retain the binding at each relevant
   site, the scoped member or implicit operation and the relationship of
   its receiver and arguments to other sites. Preserve local bindings.
   A set of spellings discards the association between sites.
3. **Establish current interfaces.** Use the earlier producer's current
   results for changed headers and the database's valid results elsewhere.
   An empty replacement supersedes all old outgoing edges of that role.
   Treat mutually dependent headers as a group. Never assume the old
   signature of a second edited declaration is current.
4. **Prepare inference together.** Start with still-valid semantic inputs
   and current resolution and interface requirements. A previous use is
   useful only while its justification survives. Replacing a call to a
   large subsystem with a literal must not fetch the deleted call's whole
   closure. Old edges still serve invalidation and comparison.
5. **Infer once with closed inputs.** Inference owns unification, defaulting,
   applicability, ambiguity and evidence. It receives no store, callback
   or lazy declaration handle. A missing input outside the promised set
   is a selection error. An absent member in a complete lookup is a
   language diagnostic.
6. **Publish direct changes.** Compare the producer's outgoing relation
   for recomputed owners. Submit only additions and removals. Publish each
   result with its edges. Downstream passes consume these facts directly.
   Evaluation selects initializer code first and publishes the callable
   targets in the resulting value before runtime selection.

A batch here means all keys are available before one database selection
starts. A recursive query can traverse arbitrarily many stored edges in
one batch. Fetching several payload kinds from the selected IDs can use
a fixed number of statements. Any later request whose keys depend on the
returned payloads is another round, even if a callback hides the request.

## What follows from the invariant

Suppose `A` starts calling `E`. Every relevant edge from `E` through `F`
and `G` to `H` is current. Resolve `E`, union it with the other new roots,
and select that closure once. No additional batch is needed for `F`,
`G` or `H`. Cycles and shared tails require a visited key that includes
the role whenever the role changes the successors.

For `zone.offset(instant).total_seconds()`, the
[time interfaces](../standard/time/time.strat) give `TimeZone.offset`
a result of `Duration`. A selector with the ordered member sites, the
declared type of `zone` and the result head can select the visible
inherent method `Duration.total_seconds`. The edge from `offset` to
`Duration` supplies the result type. The next lookup comes from the
**edited body**. Neither `offset` nor `Duration` depends on every method
a future caller might use on that result.

This distinction also explains when one additional batch suffices.
An earlier phase can supply a complete set of new lookup keys if every
remaining requirement follows from those keys and current stored
relationships. For example, independently determined receiver types can
supply all terminal inherent method keys together. This requires the
selected signatures' own requirements to be closed and no further lookup
to depend on a new inferred result. One new root per edited definition
is neither necessary nor sufficient. The issue is dependence between
successive discoveries.

For each direction, deduplicate the starting keys before expanding them.
For a visited key set V the intermediate edge count is the sum of the
indexed adjacency lengths over V, including rejected candidates. Count
package versions examined before active-version filtering too. Group
identical lookup keys before enumerating providers. Joining s use sites
to p providers first can produce s × p rows even if all sites share a
key. Return the selected IDs once and use them for payload reads. A
second frontend traversal of the same edges would repeat selection.

## A counterexample for the current rows

Consider the record `Pair[First, Second]` with fields `first: First`
and `second: Second`, as in the [inference probes](probes/inference.tests.strat).
A type `Root` has a visible inherent method `next`. Compare two possible
stored signatures.

| Result of `Root.next` | Referenced type IDs | Receiver after `root.next().first` |
|---|---|---|
| `Pair[Left, Right]` | Pair, Left, Right | Left |
| `Pair[Right, Left]` | Pair, Left, Right | Right |

Give each child its own `next` method. In either program edit only a
caller to introduce `root.next().first.next()`. No old caller edge
identifies either new call. All providers are unchanged within each
program. The choice between the two second methods belongs to the caller.

[TypeReferences.collect_signature](pipeline/frontend_database.strat)
walks the output type into a set of definition IDs.
[declaration_dependency](database/schema.strat) keys rows by consumer,
target and role. The two outputs above give the same type references.
The encoded interface retains the order. Its hash can detect change but
cannot tell the selector which argument occupies slot zero.
[Member checking](type_checker/infer/expressions.strat) needs precisely
that information. Even granting an exact index by receiver and method
name, the references alone cannot select the second method.

### Why one extra batch does not repair the representation

Repeat the example as a binary tree of distinct receiver types. Each
internal type has one `next` method returning its two children in a pair.
Choose the order independently at each node. A single edited expression
repeats `.next().first` down one path. Give every leaf its own `finish`
method returning the same primitive type. End the expression with
`.finish()` so the caller's expected type reveals no path. The tree is preexisting.
No unchanged method calls a child method. Each selected signature refers
to two child types, so the required path and its immediate type inputs
have size linear in the depth.

Assume the selector sees declaration identities, unordered dependencies
and the entire edited expression. Only reading a method's interface
reveals its child order. Give the selector an initial batch of arbitrary
interfaces and **one more** batch chosen after inspecting the first.

* At depth m there are 2ᵐ disjoint subtrees. If the first batch reads
  fewer than 2ᵐ method interfaces, at least one subtree is untouched.
* Choose the orders above it so the caller enters that subtree. Even
  granting the exact entry node before the second batch, every order
  inside that subtree is still possible.
* With m more steps remaining, the last batch must cover every internal
  node there. Omitting any one leaves a possible path whose next receiver
  cannot be determined. There are 2ᵐ − 1 such nodes.

For depth 2m, at least one batch can therefore require exponentially many
interfaces for a linear path. This is a worst-case argument about which
facts are visible to the selector. It applies even when every stored
dependency is valid and the affected set contains only the caller.
Reading all signatures into a SQL intermediate would incur the same
work. A selector that can directly follow the ordered result projection
escapes the argument.

## The next design to evaluate

Preserve the information the interface producer already establishes. In
the example the method owns its result type, the pair application owns
its ordered argument slots and the field declaration identifies its
parameter. The selected syntax supplies the field and the following
member site. Following these facts binds `First` to exactly one child.
No inference rule is needed to choose between these two concrete types.

A possible representation makes these parts of the interface directly
addressable by owner, type occurrence and slot. Replace the corresponding
lossy projections wherever the richer relation suffices. Do not maintain
a second selection graph or persist all possible method chains. The
mechanism must justify its storage and publication cost across the whole
compiler before adoption.

For the tree, each step uses one known receiver and member, one result
application and one field projection. There are a constant number of
keyed matches per step and one continuing receiver. The traversal needs
the site and instantiated type in its state. Deduplicating by declaration
alone would conflate different applications of `Pair`. Unrolling one SQL
join per source site would violate the statement structure requirement.

### Where this argument stops

[Instant subtraction](../standard/time/time.strat) returns `Instant` for
a `Duration` argument and `Duration` for an `Instant` argument. Once both
types are known, the trait application has a specific input tuple. If the
right operand is itself inferred, the selector needs another fact before
it has that tuple. The [solver](type_checker/infer/solver.strat) may
default a literal or solve a pending goal to obtain it. The
[implementation matcher](type_checker/interface/impls.strat) can also
obtain output substitutions by satisfying conditional premises.

The probe `traits: bound selects impl matching subject and target type
arguments` supplies the target of `convert(pair)` from its enclosing
return type. The probe `output parameters: bound on output parameter of
unknown type defers inference` requires `CannotInfer` for an unconstrained
source. Unique availability in the database cannot substitute for a
justified type. Both cases require preserving the direction of type
information through the edited sites.

The open question is whether these sites admit a closure-proportional
set of candidate signatures from existing facts. Supplying several
candidates is valid when their size is justified and inference remains
the sole authority on applicability. The number of winners does not
bound the number of candidates. A join of r receiver types with k
argument types can examine r × k pairs before testing any premise.

## Resume here

1. Use the pair example to specify the smallest authoritative interface
   representation that supports ordered projection. Account for generic
   substitution, scope, forwarding and shared type expressions. Compare
   the rows it replaces with the rows it requires.
2. Apply the same test to the subtraction and generic probes. For each
   unresolved input identify its producer, the key available before
   inference and the size of every candidate relation. Include a cold
   body, simultaneous provider and consumer edits, a removed method and
   a newly ambiguous lookup. A previous successful call cannot be a
   prerequisite for correctness.
3. Establish zero extra rounds where possible. Admit one explicit
   intermediate phase only with a completeness argument for its output
   keys. No phase may retry a missing lookup, cap a frontier loop, replay
   inference, scan unrelated packages or issue queries from the solver.
   If the remaining cases require a language change or a weaker criterion,
   stop and raise the smallest counterexample before implementation.

Review the combined change against the original criteria at each boundary.
An unchanged check materializes no declarations or graph. Edits load
metadata proportional to the relevant closure. Each semantic input has
one evident producer and one persistent representation. Forward selection
and reverse invalidation use the same rows. Each selection traverses its
relationships once. Unchanged edges incur no publication work, including
staging. Progress uses selected counts and aggregates. SQL bounds and
intermediate cardinalities must be apparent in the code. Delete replaced
mechanisms completely. Verify a smaller production implementation and
faster cold, unchanged, single-edit and multi-file builds against the
same baseline on liquid. CI and benchmarks verify the design.
