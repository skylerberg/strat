# The code database

Design proposal. This describes the intended replacement for the current invalidation and loading protocols. The examples use the compiler at `72d4294ba` and the experiments in [#2612](https://github.com/skylerberg/strat/pull/2612).

A check maintains a database of program facts. A definition is the unit of source identity. A computation owns one or more facts about that definition. A consumer depends on the **particular facts it observes**. The pipeline decides which computations to run. The database supplies sets of inputs and publishes the resulting changes.

Consider a function with an inferred body, a declared signature, a precondition, and a proof. Changing a string in the body can change executable code without changing the signature or precondition. Changing a constant in the precondition can change the obligations of every caller without changing a byte of the function. Adding a method elsewhere can make a formerly valid call ambiguous without changing either endpoint of the old call.

A single earliest dirty pass on the function cannot express these distinctions. A more precise graph walk over the same representation cannot recover information we never recorded.

## Contract

For a source snapshot, toolchain, configuration, target set and command, the observable result must agree with a clean run. This includes failures, locations, proof holes and their paths, executable behavior, and which tests may reuse an outcome. Execution time, worker order and the provenance of reused results may differ.

1. **Recompute** a requested computation when it lacks a valid result or an observed input has changed. Stop at each unchanged output independently. Some analyses have a mutually recursive group as their smallest independent computation.
2. **Persist** the difference between the previous and current facts, observations and bindings. Recomputing a result does not by itself justify rewriting its value. A changed observation can require a write even when every output is equal.
3. **Load** enough metadata to schedule a sound set of candidates. Select payloads separately by kind and identity. A candidate for rechecking a proof does not authorize fetching its body.
4. **Bound database executions** by the structure of the command. No term in that bound depends on packages, files, definitions, edges, graph depth, solver calls or workers.
5. **Publish coherently**. A reader sees facts and their justifications from one version. A superseded writer cannot alter that version's successor.

Minimality is relative to explicit semantic observations. For example, a solver may need to rerun when its normalized goal changes even if both goals happen to be true. Recognizing all semantically equivalent programs would itself require solving the problem the compiler was asked to solve. Define equality for each fact and make conservative dependencies visible.

## Why the last design missed

On liquid the unchanged check in #2612 returned 22,784 declaration records and 22,784 proof records. Nobody needed to recheck a body or prove a goal. The public frontend and proof result required fully populated tables even to report success.

Adding a defaulted field to `TypeInterface` checked 26 signatures. Main processed groups of 1, 17, 1, 6 and 1. The revision shared signature validation and reduced the sum of elaboration, type facts and signature checking from 106 to 15 ms. Both builds issued three graph reads. The revision reduced graph metadata from 16.3 to 9.0 MiB but increased body data from 29.6 to 39.8 MiB. The recursive queries alone took 2.21 s versus 0.87 s in the instrumented runs. Total median time rose from 9.25 to 10.56 s.

These measurements used the same temporary target with an earlier lexer because both compilers failed the same lexer proof on the unmodified target. They diagnose the two implementations. They do not predict the speed of this design.

There are three separate questions.

| Question | Authority | Direction |
|---|---|---|
| Can the previous result still be used? | The inputs the previous successful computation observed | Changed fact to previous consumers |
| What could the current computation need? | Current syntax, resolved names, typed summaries and the rules of this analysis | Selected computation to possible prerequisites |
| What must the command return? | Current target selection and command semantics | Requested result to the projections needed to present it |

For an evaluation, the first answer includes the call on the branch that ran. The second may include both branch targets. The third can be one value. Treating all three as ordinary reference reachability produces either stale results or excessive loading.

## Identity and relations

Use stable logical keys at the boundary. Intern keys to small integers inside a database. Keep the canonical key and check equality on interning. A digest accelerates comparison. It must not silently identify distinct keys.

- A **package slot** identifies a package in the resolved package graph. Two instances with the same display name can have different bindings. A workspace binds each slot to one source revision and its dependency slots, including production and test visibility.
- A **subject** identifies a declaration by its existing definition identity in a slot. Generated definitions also identify their origin and role. Defaults, derived implementations, inherited methods, law instances and intrinsic contracts need real keys. Files, lookup questions, module exports, recursive groups and toolchain inputs can also be subjects.
- A **fact key** is a subject, a projection and the relevant configuration. A **computation key** is an owner, a rule and its relevant configuration. A target architecture belongs to an evaluation that observes it. A different C compiler flag should not disturb name resolution.
- **Revision** identifies a particular publication. **Value identity** identifies canonical content. A revision change alone never forces all computations to run.

The following are logical relations. All references are interpreted in one binding of the package graph. The storage layer resolves that binding before traversing edges. A bare definition ID cannot select among package versions.

| Relation | Key | Other data |
|---|---|---|
| Workspace | workspace | generation, compiler semantics, package bindings |
| Source | slot, file | module, source digest, syntax, imports, declaration membership |
| Definition | slot, definition | file, origin, owner, kind, visibility, stable syntax anchors |
| Computation | computation key | rule version, successful completion, owned output keys |
| Fact | fact key | unique producer or source, value identity, optional payload reference |
| Observation | consumer, fact key | observed value identity, including absence |
| Requirement | computation, input role, selector | direct prerequisite or lookup pattern, guard, requested projection |
| Pending | computation key | unresolved input change or missing required result |
| Payload | format, content identity | canonical binary representation |
| Diagnostic | computation, diagnostic key | code, arguments, relative anchors |
| Membership | selection, member | package targets, test groups, proof groups and emitted items as applicable |

A computation with several outputs has one input set only when those outputs genuinely have to be produced together. Split it when a consumer can establish or validate one result independently. Do not make one database row per field of every record. Separate projections when they have different producers, consumers, equality, validity or loading costs. Several projections can share physical storage if this does not require fetching unrelated bytes.

Store each direct observation once with a primary key by consumer and a covering index by input. Both indexes include the binding needed to exclude other workspaces and package instances. Store producer-to-output membership explicitly. Keep scheduling metadata out of payload pages. A dependency on an absent name must survive deletion of the declaration that once supplied it. Its key denotes the question, not a foreign key to that declaration.

Requirements describe possible inputs. Most are a view of facts the compiler already produces, such as a resolved name, a field type, a call site or a contract reference. Store a separate direct relation only where an indexed projection is necessary. Never maintain two independent lists of the same calls. Never store every transitive path. A change to one leaf in a chain should not rewrite a transitive dependency list at every ancestor.

### Sharing and publication

Keep one current binding per workspace. An exact shared package edition is immutable and binds its dependency editions. Its identity covers compiler semantics, source, dependency bindings, origin and relevant options. Component hashes for cyclic package imports use the whole component with canonical internal references. Never compute a recursive hash by following a cycle.

A local package can mount one immutable edition and own a sparse set of replacements and deletions. Apply replacements and tombstones by logical row key to outputs **and outgoing observations**. A reverse lookup unions base and local index hits and excludes shadowed base observations. Deleting a producer shadows all its rows. A changed observation alone leaves equal output rows in the base. Resolve external input keys through the local binding. Keep a single base, with no history chain to traverse on a read.

A new workspace can use an exact edition, or use a compatible edition as the starting point for a real source and binding diff. Similarity chooses a starting point. It never certifies a result. A package with no common file still has a well-defined diff. Rebinding a dependency compares its exported facts and lookup membership, including removals. Do not rewrite all dependents just to rename a physical package row.

To share a local result, freeze a complete edition with its bindings before exposing its content key. Reuse immutable payloads. If flattening membership or building reverse indexes costs a package scan, charge it to edition publication and measure it separately. Ordinary edits must not flatten the package. Keep incomplete work local. Never advertise the old content key of a mutable row.

## What each rule observes

| Rule | Inputs and observations | Outputs with separate equality |
|---|---|---|
| Parse and declare | Source bytes, parsing mode, module membership, expansion inputs | File syntax, definition membership, header syntax, body syntax, locations, generated declarations |
| Resolve | Referenced names, lexical binding structure, imports, grants, visible declarations, resolved lookup answers | Header bindings, body bindings, diagnostic anchors |
| Elaborate | Resolved header, parameter and container headers, constants in types, applicable bounds | Declared signature, fields and variants, trait requirements, defaults, laws, associated bindings |
| Analyze types | Field types, representation, relevant trait and implementation facts | Type properties, layout inputs, termination and coherence results |
| Check bodies | Resolved body, signature projections, method candidates, applicable bounds, defaults, pattern shapes | Typed Core, calls, instantiations, contract expressions, evaluation requests |
| Lower and check ownership | Typed operations, effects, ownership properties and selected form sources | Executable MIR, defaults, ownership result, disjoint pairs, run sites |
| Evaluate | Initializer or assertion, target semantics, actual reads and executed calls | Value or reported outcome, observed execution dependencies |
| Analyze proofs | Typed clauses, call and assumption relations, evaluation values, recursion and termination facts | Obligation inputs, effective contracts, abortability, comparison requirements |
| Prove | Normalized obligation, actual assumptions, relevant group results, solver semantics | Proof status, holes, reliance edges, proven comparisons |
| Generate code | Reachable specialization, MIR, layout, runtime ABI, folded values, target and profile | Lowered item, source map, emitted unit, link membership |
| Test | Selected executable behavior, providers, capabilities, toolchain, run policy | Deterministic outcome and output, or an explicit requirement to run |

This is an ownership table. It does not prescribe this many database round trips. For instance the typed body can feed lowering directly. Do not serialize an intermediate just to transfer it between functions. Keep a durable projection only if a later command can reuse it, inspect it, or use it to plan.

### Selection is itself an input

A lookup answer is a canonical ordered set of candidates with the ranking information used by the language. It can be empty, unique, overloaded or ambiguous. The lookup key includes the namespace, spelling, scope and import context, access mode and, for methods, the receiver and relevant trait context. Keep the scope in the identity of the question. Do not invalidate every definition in the scope.

For an edited declaration, use both its old and new contributions to find affected questions. Index subscriptions by the discriminators known at insertion, for example member name and receiver head. Also index changes to imports, trait visibility, defaults, negative lookup and generic or blanket implementations. A newly public trait can supply a method when no implementation row changed. Re-evaluate the matching questions and propagate only changed answers. Track the applicable set even when one candidate won.

Use a conjunctive rule when both a receiver and a trait must be available. Index each unsatisfied premise. Fire the rule once when its final premise becomes true, in either order. Represent home, system and builtin rules explicitly. Distinguish the visible set used to search for candidates from the selected implementation and from its body. An implementation used by one call does not make every sibling implementation a body input.

### Contracts and proofs

Split a clause's typed expression from the meaning imported by a caller. A precondition can refer to a constant, a transparent definition, a model, a default, or the guarantee of another call. Produce a normalized clause and explicit references to the facts its interpretation uses. A change in one of those facts must reach consumers even if the printed clause never changes. Compare the normalized meaning including its external semantic inputs. Canonicalize bound names, substitutions and component-local references. Keep locations separate.

An ordinary call observes its selected signature for inference and its effective contract for proof. A proof that unfolds a definition also observes the relevant body. An evaluated assertion observes the result of evaluation. A cost argument observes the cost facts it uses. A proof relying on non-abort observes a derived non-abort fact. Maintain that fact over direct run edges and local abort sites. Changing a reachable body that preserves the fact need not invalidate every caller. Record implicit dependencies such as the storage-range intrinsic contract at the operation that creates them.

A proof of a callee and the contract a caller assumes are independent outputs. If the callee acquires a proof hole while its guarantee remains identical, update reachability of the hole for refusal reporting. Reuse a caller proof that observed only the guarantee.

Keep the run, assumption, proof reliance, type reference and instantiation relations distinct. A cycle of one relation is not a cycle of all of them. A proof's previous observations determine validity. To plan a new proof, use the current typed clauses, lowered operations, call summaries and group analysis. No proof blob participates in deciding whether to load a proof.

A normal check needs aggregate completion, current diagnostics and the requested proof status. A termination check needs comparisons for its component. A build needs the path from a reachable item through reliance edges to any hole. Give those queries separate projections. Preserve the shortest-path and tie-breaking rules in `pipeline/refusals.strat`. Resolve hole anchors against current positions only for the selected report. A full proof graph remains an explicit inspection result.

## From an edit to a schedule

Capture a source manifest and resolve package bindings. Include deletions, moves, changed options and changes to toolchain inputs. Compare the manifest in bulk. Parsing returns the definitions of changed files and their individual projections. Diff the union of old and new keys. Moving a span can change locations without changing any binding. Removing a generated member retracts its outputs just like deleting source.

For each package and rule family maintain membership, outstanding work and a count of reportable results. Update counts from membership and status differences. The absence of pending work proves completion only for a covered domain and rule version. A new domain starts uncovered. Enumerate its members once to establish coverage. For a covered domain, select pending keys and sparse reports by index. An unchanged check still discovers source files and checks bindings. It need not reconstruct the declaration table or enumerate successful proofs.

### Close the inputs of a phase

A phase starts when an earlier analysis has established new information that determines the next set of inputs. A phase ends with an in-memory difference of facts. Only the following operations have database access.

1. **Select candidates.** Start with missing computations, pending keys and previous consumers of changed input facts. Include affected lookup questions. For a flat phase this is an indexed join. For dependencies inside a phase, expand possible changes through owned outputs and the reverse observation index. Stop at the phase boundary. A candidate marks a possible need for work.
2. **Select prerequisites.** Use the current requirements of those candidates. Follow a prerequisite to its producer only if the producer needs analysis in this phase. A current stored result is a leaf unless the rule requests a structural traversal, such as the run graph of an evaluation. Return the relevant direct edges and value identities. Include the previous observations needed to validate candidates.
3. **Fetch values.** Resolve selectors and guards already decidable from metadata. Subtract inputs supplied by this command. Read missing projections by key in bulk. Pass immutable, typed inputs to the analysis. The analysis has no database capability.

The first two steps can share a statement. A flat phase often needs only one join returning the selected values. A newly computed result crosses a phase boundary only after comparison. For example, if ten thousand bodies use a signature, deciding equality of that signature before entering body checking avoids even enumerating those bodies on an equal result.

Represent the current relation as stored rows minus removed or replaced keys, union the new rows. Pass these differences as bound relations through `strat_rows`. Keep the previous observation index available until publication. A deleted producer still has consumers. A newly inserted call needs the new callee's summary even though the old index has no such edge. For a new consumer whose requirements depend on an earlier phase, that phase supplies its current selectors.

In a recursive SQL query use `UNION` on the identity of the expansion, for example a bound fact key and input role. Keep paths, depths, payloads and provenance out of the recursive key. Join the reached keys to direct adjacency and emit each requested edge once. Deduplicate roots across packages and workers before expansion. A recursive join for a call target must seek the appropriate index by source and role. A reverse join must seek by observed input. Inspect both plans on the actual schema.

Assign each traversal to one analysis. For example, compute run components and the condensation graph once for the affected region. Pass those results to termination and abort analysis where their edge semantics agree. Retain the direct edges needed by subsequent analyses in that command. Extend a selection only for newly required keys or roles. Avoid sending a previous closure back as a fresh set of roots. SQLite can visit edges to select the region and the compiler can visit them to schedule it. Count both costs. Where scheduling needs all of the same adjacency, return it with selection and remove any second query that rediscovers it.

### Worked selection for an interface edit

Suppose a field is added to a record with a default. The type definition owns distinct facts for the field names, each field type, the construction defaults and representation. The old sources contain a projection of an existing field, a constructor omitting the new field and a function that just passes the record through.

| Consumer | Previously observed | Effect of the addition |
|---|---|---|
| Existing field access | Answer for that field name and its type | No inference change if the answer and type agree |
| Constructor | Set of required and omitted fields, defaults for omitted fields | Recheck construction and lower the new default |
| Pass-through signature | Nominal identity and applicable constraints | No elaboration change if constraints agree |
| Code using the representation | Layout or ABI projections | Regenerate affected units when those values change |

The constructor must observe the shape even before the new field exists. Observing each previously omitted default alone would miss the edit. Similarly, an operation that copies the record may observe a derived ownership property. Recompute that property once and compare it before scheduling ownership checks. A field access can keep its typed expression while its generated offset changes.

The interface site returns the affected type component and its external inputs. Its output difference supplies the changed shape, the added field, its default and any changed derived properties. The body site joins these keys to observations by input. Its projection for the constructor reads the current default. It has no reason to read the bodies of all functions mentioning the record. The backend performs its own join on layout changes. This separation is necessary even if the compiler currently stores all of these facts in one type interface.

### Execute in dependency order

A phase has a finite set of possible stored inputs. Its scheduler owns readiness, output comparison and propagation. Each rule receives only the available projections for that rule. A lookup operation returns an answer and records its key and value, including failure to find a member. Reads of a whole set observe its canonical membership. A branch observes its predicate and the inputs of the selected branch. Static inputs can be recorded when constructing the rule's arguments. Dynamic operations record their observations in memory. Keep the raw tables private so a rule cannot silently bypass observation. Encoding a result visits references that survived in the result. It cannot discover all the inputs used to choose that result.

Use dependencies to order candidates and changed values to activate them. Previous observations tell us which results could have become invalid. Current requirements order the producers a replacement may use. Settle a candidate after its relevant predecessors have settled. Reuse its completion if its rule and every previous observation still agree. Otherwise execute once, replace its observations and compare each output with its previous value. Emit additions, removals and unequal values. Discard equal payloads. A consumer outside the candidate set cannot acquire a new input without a change to something it previously observed, such as a lookup answer, or a change to its own rule or source. This is the completeness obligation for every rule.

For the following examples an arrow points from a producer to a consumer.

| Edit | Required work |
|---|---|
| A → B → C → D → E, A changes and B produces the same value | Validate B and run it if its observed input changed. Settle the rest without running them. Inside one recursive phase the planner may already have selected their metadata. |
| A → B → D and A → C → D, both branches change | Wait for both branches. Run D once with both current inputs. If only C changes, D still sees B's current result. |
| B changes its input from X to Y and returns the same value | Replace B's observation of X with Y. Leave B's value and downstream consumers alone. A subsequent edit to Y reaches B. |
| A method becomes visible and displaces a previous choice | Change the candidate answer, rerun selection, and supply the new target. Remove the old subscription where it no longer applies. |
| The same signature feeds a body and a proof through different projections | Activate each consumer only on a change to the projection it observed. |

A worklist can iterate in memory. It consumes ready computations and releases their successors. It never restarts a pass over the whole program. Partition independent work among workers after selection. Merge their deltas by unique producer. The timing of a phase should report distinct candidates, computations and group iterations. Combining the repeated rows in a timing table would leave the underlying work unchanged.

### Recursion and conditional inputs

Compute strongly connected components of the semantic relation for the analysis. On an edge insertion between components, the possible merge is confined to components reachable from the target that can reach the source. On deletion inside a component, reconsider the old component for splits. For simultaneous edits include the old components touched by deletions and account for all new edges together. Compute components on the resulting region with unchanged boundary summaries. Recompute membership and outgoing facts separately. A group observes its external inputs once. Store member-to-group membership instead of all pairs of peers.

Use the language's rule for each cycle. Diagnose an illegal constant cycle. Solve a monotone dataflow problem to its fixed point. Analyze mutual termination as a group. Each analysis needs its own termination argument. Comparing group outputs separately can stop propagation to callers of unaffected members.

A possible call on an untaken branch cannot by itself establish recursion for execution. Resolve guards in memory as their inputs become available. A conditional requirement can reserve inputs without introducing a readiness constraint. For evaluation, execute the selected control flow over the supplied program. For type inference, solve constraints with the supplied candidate sets. A new family of requirements that only becomes known after inference belongs in a subsequent phase.

The planner must show that every possible read is supplied. For an indirect call with an unresolved target, select all compatible targets under the known dispatch constraints. For specialization, supply generic templates and construct instances in memory. Do not assume the set of instances from the previous build is complete. An unavailable input is a defect in planning. There is no fallback query from the rule.

There is a limit to near-minimal loading. Imagine a chain where each executed body chooses between two new callees using a computed value. With unbounded depth, any fixed number of read boundaries can leave a subtree whose decisions require unread bodies. A sound plan may need that entire subtree. A cheap stored summary that determines a choice can narrow it. Otherwise charge the excess to that specific unresolved selector. This is why a bound on SQL executions cannot guarantee a bound on bytes relative to the executed path.


## Partial commands and publication

### Preserve the first unresolved consumer

Define the validation domain from the command's package dependencies, visibility, enabled rule families and requested products. Include prerequisite domains. A package check covers its required packages. A narrower command must either validate that same domain or intersect outstanding work with the prerequisites of its requested products. This choice affects work and must be explicit in the command semantics. Never use an outstanding result as a settled boundary input.

The publication difference includes the join of changed facts to previous observations, including consumers outside the command. Add an outstanding entry for each skipped consumer whose witnessed value differs from the final value. Retain its previous observations. Add missing results for new members of covered domains. Remove deleted consumers and clear entries for validated computations. Keep a pending entry until **all** of its causes have been resolved. Apply the set difference once. Partition consumers into active and skipped sets during the first reverse lookup for each changed input. Carry the skipped keys to publication.

Suppose A changes, B depends on A, C depends on B, and a command skips B and C. Only B needs a pending entry. C's old completion is conditional on validating its prerequisites. A later command requiring C selects outstanding work in the prerequisite domain before accepting C. If A has reverted to the value B observed, clear B's entry without running B. If B runs and returns its old value, C is still valid. If B changes, process C or leave C pending. The same rule applies when `--skip-proofs` leaves proofs outstanding and when tests are omitted.

An unchanged stored fact behind a pending producer cannot serve as evidence for a newly selected consumer either. Resolve prerequisite domains in pipeline order. Within a recursive phase include pending producers and the possible forward effects of those producers in the schedule. Expand a required recursive group to its semantic unit. A newly introduced input that was outside the previous domain brings its current prerequisites into scope before execution.

The invariant is that every path from a changed input to a potentially stale result passes through an unsettled consumer or an already validated cutoff. Initially the first old observation that differs provides this frontier. Settling a consumer either restores the old value or moves the frontier to every consumer of a changed output. Membership additions supply missing roots. Deletions act as changes to absence. Complete observations and a coherent snapshot are essential to this argument.

### Commit one version

1. Capture the workspace incarnation, generation, bindings and immutable edition identities. Read each batch in a short snapshot that checks the same identities. End the read transaction before doing expensive compiler work.
2. Accumulate a typed difference for the command. Keep the original value identity for each replaced key. Normalize repeated changes against that original version. Stage only final payloads with new content. Keep source manifests and command results associated with the captured input snapshot.
3. On a failed check, return the current diagnostics and discard the tentative publication. The last successful version remains a baseline for the next diff. It cannot certify the failed source. This choice can repeat work across failures. A successful partial check can publish with outstanding work.
4. For a nonempty difference, start an immediate transaction. Compare and advance the generation conditional on the same incarnation and bindings. Apply the fact, observation, membership, diagnostic, pending and binding differences together. Roll back the entire transaction on any failure. A read-only result needs no generation update.
5. Report a superseded command if the version changed between batches or the conditional update failed. Return a distinct contention error if the database is unavailable. Never replay a stale delta. A new invocation captures a new snapshot. Concurrent checks of disjoint packages in one workspace can conflict under this deliberately coarse protocol.

A generation certifies the database snapshot. It cannot lock the filesystem. Recheck the manifest before installing build products and identify the source version in the output. Use immutable names for completed products and atomic replacement for the selected output. Do not hold a database writer while compiling, proving, linking or running tests. A test result arriving later must identify the exact program, provider inputs and policy it ran against. A provider with untracked mutable inputs requires execution. Preserve the distinction between running a test and loading a previous outcome.

Prevent identifier reuse across pruning, including workspace recreation. Keep mounted editions live by reference. A live command must either pin an edition or detect its disappearance before using any further rows. Validate payload format, identity and required references on decode. Report corruption separately from absence. Verify archive provenance, dependency bindings and completeness before exposing an imported edition. Collect only owned, unreferenced data. File modification time alone proves neither ownership nor liveness.

This protocol addresses the classes of failure exercised in [#2602](https://github.com/skylerberg/strat/pull/2602). It still has a writer cost proportional to the final difference. Measure lock duration on a cold publication and on concurrent workspaces. Moving immutable payload writes outside the transaction would require a lifetime protocol for unpublished data.

## The SQL bound

Count an execution each time a statement starts, including repeated executions of a prepared statement. Count transaction control, validation, cleanup and error paths. A script must account for every statement. Stepping through rows of one execution contributes row work. A callback that executes another statement contributes another execution. Exclude hidden SQL from row providers, triggers and user functions. Use a fixed schema and bound binary relations for variable sets. A variable-length script or a loop over chunks violates this design. Specify the representation's size limits and fail explicitly on unsupported input sizes.

The coordinator has a fixed sequence of read sites. This is the proposed decomposition for a full command. A row names the information that first makes the next selection possible.

| Site | Information available | Selection |
|---|---|---|
| Inventory | Manifest and resolved package graph | Bindings, changed files, coverage, outstanding keys, report counts |
| Declaration comparison | Parsed files | Previous contributions, generated members, affected lookup questions |
| Resolution | Current contributions and imports | Lookup answers and affected name uses |
| Interfaces | Resolved headers | Signature, constant and type dependencies, component inputs |
| Bodies | Current signatures and type properties | Affected bodies, dispatch candidates, inference and lowering inputs |
| Evaluation | Current executable operations and requests | Potential execution dependencies and selected MIR |
| Proof analysis | Current clauses, run edges and evaluation results | Affected components, assumptions, comparisons and obligation inputs |
| Proof | Current obligations and group facts | Required proof inputs and reusable comparisons |
| Product selection | Entry points, proof outcomes and selected tests | Reachability, refusal paths, instantiation and layout inputs |
| Emission | Selected specializations and profile | Required MIR, emitted units and object identities |
| Test selection | Executable identities and provider policy | Eligible outcomes and selected reports |

Each site has a fixed list of statements. Combine adjacent sites if the second selection uses no new information. Split one only when the new discriminator and the avoided work are identified. Check-only commands can omit product sites. For a proof-only command without a subsequent product site, include skipped-consumer selection in publication. A skipped empty selection can reduce the observed count. Adding another package, branch of a diamond, recursion level or worker cannot add another site. Require an explanation for every difference in statement traces between edits.

For a concrete read site with one candidate statement, one prerequisite statement and one payload statement, budget one begin, one version check, three selects, one commit and at most one rollback. That gives seven executions including a failed commit. The three selects must be named operations with fixed result schemas. Use separate statements for unrelated projections when a combined join would multiply rows. Include each in the site's count.

Let `rᵢ` count the named data statements at read site `i`. Let `w` count the named publication statements after the generation guard. One delete and one upsert per mutable relation, with differential joins, contribute two to `w`. Immutable insertion contributes one. The proposed bound for one command against an open store is

```text
sum over read sites i of (rᵢ + 4) + (w + 4)
```

The four publication slots cover begin, conditional generation update, commit and rollback. If all eleven sites used three data statements each the expression would be `81 + w`. This is an illustration. The exact number follows from the final statement inventory. Include separate fixed terms for database initialization, edition import or export and any later publication of test outcomes when the command performs them. Bulk link all packages and bulk import selected editions. A bound for one package multiplied by package count fails the command contract.

Make the proof follow the call graph. Only the concrete coordinator and statement implementations may use `Sql`. Give each primitive one execution or an explicit verified composition. Charge the transaction wrappers, including error exits. The coordinator composes their Strat cost bounds. A function that iterates over data must have no SQL capability, including through callbacks. Row decoding consumes a cursor for the current statement only. Audit the trusted SQLite boundary against statement tracing. The current `Store.read_batch` and `Store.write_batch` boundaries alone cannot prove the command bound. In particular, eliminate the package loop in `link_packages_in_tx` and the retry in `sync_packages`.

A fixed bound allows an optional site. It gives no license to run the same selection twice. A recursive query can still scan a whole table for each reached key. Measure statement executions, SQLite work, rows returned, distinct edges expanded, bytes decoded by projection, computed keys, changed keys, durable row changes and writer time separately. For indexed traversal the target is one expansion per reached key and role plus its incident edges, with index seeks and deduplication costs. Add actual payload bytes, analysis work and changed index entries. A ubiquitous type can legitimately reach most of a project.


## Code ownership and replacement

Start at the command's return type. A successful check returns a report. A build returns selected products or a refusal. A test command returns selected outcomes. An inspection command returns the requested projection. No common return type requires a populated frontend, every checked ID, or all proofs.

| Owner | Responsibility | Remove |
|---|---|---|
| `packages` | Capture the input manifest and resolve bindings | Per-package store calls during discovery |
| `database` | Bind versions, select indexed relations, decode values and publish differences | Pass-depth invalidation, whole-package copying on edit, independent pass commits |
| `pipeline` | Select command domains, compose fixed read sites and transfer typed differences | The shared mutable `DatabaseSession` as a parameter to analyses, global `checked_ids` as evidence of completion |
| Resolution and type checking | Define lookup keys, signatures, observations and component semantics | Repeated whole-environment preparation for each ready set |
| MIR and evaluation | Export run sites and execution inputs, record actual evaluation reads | Whole-body loading to recover call metadata |
| Prover | Define obligation identity, assumptions, groups, comparison and reliance results | Proof decoding for invalidation and reconstruction of `ProofGraph` for every check |
| Backend and tests | Define item reachability, object inputs, run policy and report projections | Loading all item stamps and outcomes before selecting products |

For instance, the body site takes changed signature keys, changed body bindings and outstanding body keys. Its read returns selected body syntax, bindings, the applicable signature projections and previous identities. Inference returns typed results and observations. Lowering consumes the changed typed results and its own changed inputs. The coordinator passes changed run sites to evaluation and proof analysis. No inference function accepts a store. No proof function calls inference. The inputs and outputs belong to their individual rules. Avoid a single record holding every relation.

Replace `dirty_from_pass` and the depth masks in `database/writes.strat` with the direct observation difference and pending frontier. Retain the existing discipline of skipping equal edge writes. Move dependency authority out of binary encoders. Replace contract text comparison in `pipeline/frontend_database.strat` with semantic projections. Replace `list_clean_proofs` in `database/store.strat` with coverage and selected status reads. Remove the need for `FrontendOutput` to transport unrelated results to later passes. Keep the binary codecs, stable identity machinery and indexed batch transport where they meet these contracts.

Treat the forward-loading stack [#2591](https://github.com/skylerberg/strat/pull/2591), [#2592](https://github.com/skylerberg/strat/pull/2592), [#2593](https://github.com/skylerberg/strat/pull/2593) and [#2612](https://github.com/skylerberg/strat/pull/2612) as experiments. Retain their useful regression cases, measurements and independent simplifications. A generic forward closure over all reference kinds cannot implement the input contract of each rule. Do not keep two invalidation engines or a flag selecting between them. Use the schema change to start a new database. Compare independent compiler binaries during development.

## Acceptance criteria

A clean run establishes correctness of the result. It says nothing about excess work. For small database tests assert the exact changed fact keys, computations, payload kinds, observation differences and outstanding keys relevant to each claim. Record the reason a key entered a set in test instrumentation. Keep this provenance out of durable program facts.

| Case | Observable claim |
|---|---|
| Location-only edit | Diagnostics move. Semantic payloads and proofs retain their identities. |
| Body edit preserving MIR and effective contracts | Callers retain their proofs. Unchanged MIR has no write. |
| Constant changes the meaning of an unchanged clause | Caller obligations change even with identical contract text. |
| A default changes | Calls omitting the argument observe the change. Explicit arguments avoid that dependency. |
| A provided method becomes visible, then disappears | Lookup changes in both directions without an old edge to the new method. |
| Evaluation changes branches with equal results | Execution observations change. Downstream value consumers stay valid. |
| Recursive groups merge and split | Membership and termination agree with a clean analysis. Unrelated groups stay untouched. |
| Two inputs change in a diamond | The join runs once after both inputs settle. |
| A proof is skipped, then its input reverts | Validation clears the outstanding entry without proving again. |
| A shared consumer is replaced locally | An edit to its former dependency affects only bindings still observing it. |
| A writer loses its generation or a workspace is recreated | Old facts, edges and test outcomes cannot enter the successor. |
| An archive or payload is incomplete | The reader reports the failure before accepting completion. |

On liquid compare the same source snapshots, toolchain, target, command and database starting states. Include cold, unchanged, body-only, type, seven-file and broad edits. Add deep chains, wide diamonds, large package counts and edits to popular facts with unchanged outputs as manual benchmarks. Separate timing runs from traced runs. Publish medians and raw counts by site. Compare statement identities as well as totals. For each increase identify the newly enabled site, selected facts and bytes. Check that increasing depth or width with the same active sites leaves the execution count unchanged.

Reject an implementation if a clean check reconstructs all definitions or proofs, a payload is decoded solely to decide invalidation, a rule can fetch missing prerequisites, or a write merely records that a computation ran. Require a concrete example and measurement for every conservative selection that dominates a workload. The decisive test is whether each expensive operation can be traced to a requested result, a changed observation, or a documented uncertainty in the current inputs.
