# Compiler dependencies

Each compiler pass defines its input relations. An entry identifies the
definition that consumes an input, the input role and the target definition.
The database of a workspace holds one version of each package, so the key of a
definition identifies it.

The [database](database/tables.strat) stores one edge for each definition and
each definition that it uses, with the set of `Kind`s of the use:

| Table | Key | Value |
|---|---|---|
| `dependencies` | source | each target, with the kinds of its edge |
| `dependents` | target, source | the kinds of the edge |

Loading reads the targets of a source, and invalidation reads the sources of a
target. `graph.write_dependencies` writes both tables in one transaction. An
edge names definitions by `StableKey`. The Core of a definition holds its
`DefinitionId`.

The write types in [the root of the database](database/root.strat) restrict
which relations each producer can publish. The binary codec encodes values.
Changing the order of fields or adding a source location to a payload
cannot introduce a dependency.

## Producers

The last column is the kind of the stored edge, if the database stores one.

| Producer | Published relation | Meaning | Kind |
|---|---|---|---|
| Resolution | Header bindings | A name in the signature resolves to this target. A generic parameter refers to its owner. | |
| Resolution | Body bindings | Only the body needs this binding. A binding in both sets belongs to the header. | |
| Declaration checking | Signature inputs | Elaboration uses these types, bounds, capabilities, methods, providers and type facts. | `Signature` |
| Declaration checking | Operations | A capability has this operation. The operation's Core adds the edge to its capability. | `Member` |
| Inference | References | The typed definition and its evidence refer to these declarations. | `Signature`, `Body`, `ExposedBody` |
| Inference | Body lookups | A `provide` expression depends on each selected implementation. Monitor checks depend on the capability and its methods. | `Body` |
| Evaluation | Evaluated calls and pattern constants | Evaluation or exhaustiveness checking used these definitions. | `Evaluation` |
| Proof analysis | References | These direct graph edges support recursion, evaluation and cost analysis. | `Reference` |
| Proof | Contracts | The proof relies on these specifications. | `ProofContract` |
| Proof | Bodies | The proof needs bodies of recursive peers or method implementations, or the locations of holes. | `ProofBody` |
| Proof | Evaluation roots | A change to a reachable executable body can change an evaluated result. | `ProofEvaluation` |
| Proof | Cost roots | A change to a reachable cost input can change the bound. | `ProofCost` |

The pipeline computes bindings from resolved targets and source positions.
The database stores the binding edges. Resolved names, brackets and holes
exist only during frontend checking.
The type walk visits bounds and capability conditions as well as
ordinary type arguments. The body walk follows calls, evidence,
substitutions, patterns and places. The frontend publishes the resulting
references with the checked definitions.
The evaluator receives the pattern constants from the same walk.
Code generation publishes no dependency. A development build stores the
machine code of each function beside the digest of its lowered body, and a
later build uses the code only if it lowers the function to the same digest.
A routine of the runtime belongs to the standard function that initializes the
hash seed or, in a test program, to the one that runs the tests.

The package source hash includes the C files. The [C object cache](foreign/c_compiler.strat)
uses preprocessed source and compiler inputs. The [foreign pass](compilation/foreign_pass.strat)
records a separate digest for test invalidation. The [module compiler](foreign/units.strat)
computes that digest from the compiled objects. The database stores a copy
for each compiled definition, target system and profile. A change clears
the test results for that build through the execution dependencies below.

## Core

The [Core program](core/root.strat) has a map per definition kind.
The database indexes declarations by stable key. Resolution uses the
source kind and owner to distinguish ordinary methods, capability
operations, implementation methods and helpers. Changes to membership
can alter that classification without changing the key.

The [loading design](DEPENDENCY_LOADING.md) selects complete definitions.
Reading a function's signature leaves references used only by its body
outside the caller's required inputs. The database can track changes to
public facts separately from body changes without storing another copy
of the signature.

The checker resolves each member to its owner and each implementation
method to its capability method. The implementing type and capability
determine the implementation's definition ID. The database and
code generator use this ID directly.

Each method retains its effective signature and the substitution for
its inherited contract. Specialization projects output arguments from
that substitution. The prover uses the same projection for size change
analysis. The checker discards its lookup scopes and grant decisions
before lowering.

## Propagation

The frontend resolves and checks the pending definitions together.
A signature fingerprint covers type facts, bounds, effective method
signatures and lookup keys. Changes to these facts can invalidate a
caller with unchanged source. When rechecking it, recover its syntax
and repeat resolution. A failure invalidates its previous success.
Lookup facts can invalidate a previous rejection when the missing
declaration appears.

The frontend follows a changed signature through other signatures and
rechecks the bodies that use them directly. Both ordinary and exposed
bodies stop this walk.

The database keeps the previous Core of each pending definition.
`write_core` compares it with the new Core before replacing the stored
edges. Identical Core keeps its results, even after a source edit.

A constant exposes its initializer to proofs. A transparent proof function
exposes its body. The database records references from both as
`ExposedBody` edges. For example, if a postcondition mentions a constant,
a proof that assumes the postcondition can depend on the contract of a
function called by the initializer. Changing that contract invalidates the
proof while preserving the caller's typed Core and ownership analysis.

A body edit can change a constant's evaluated value even when the callee's
contract stays the same. Each constant that needs reevaluation therefore
starts the same proof walk as a changed interface. An evaluated assertion
inside a function leaves the function's contract unchanged.

| Change | Edges followed from input to user | Results discarded |
|---|---|---|
| Interface | `Signature` transitively, then direct `Body` or `ExposedBody` users, then `Evaluation` transitively | Ownership, evaluation and proof |
| Core | `Evaluation` transitively | Ownership, evaluation and proof |
| Interface or invalidated constant | `Signature` and `ExposedBody` transitively, then direct `ProofContract` users | Proof |
| Interface | `Reference` transitively, then `ProofCost` | Proof |
| Core | `ProofBody` | Proof |
| Core | `Reference` transitively, then `ProofEvaluation` | Proof |
| Core | `Signature`, `Body`, `ExposedBody` and `Evaluation` transitively | Test results |

The interface of an ordinary function includes its contract and excludes
its body. Every other definition exposes its whole Core as its interface.
The cost of a call depends on the callee's contract, so a body edit keeps
the cost proofs of its callers. Deletion starts the same walks before
the database removes the definition's edges.

A result that exists is current, unless its definition waits for a new Core.
Later passes compute the results that are missing and invalidate nothing. The
exception is the C code of a foreign declaration, which is not part of Core.

A stored edge describes the inputs of the stored result. The walk therefore
follows the edges from before the change. One rule also reads the
new edges: a changed body can close a recursion through functions that did not
change, whose proofs assumed that they do not recurse. After `write_core`
stores the new edges, it discards the proof of each function that reaches a
replaced definition and that the definition reaches, by `Signature`, `Body`,
`ExposedBody` and `Reference` edges. A new definition starts no such walk, because a stored proof
can reach it only through a replaced one.

## Boundaries

Each pass specifies which inputs it needs to read. Reverse
invalidation uses the previous program's relations. An evaluation can
require both branches to be available even though only one branch ran.
A new call requires its current callee even when the previous definition
had no such edge.

The compiler lowers Core to MIR for ownership, evaluation, proofs and code
generation. Proof preparation and executable body loading still expand
frontiers with database access. Each pass publishes its results in one
transaction.

## Incremental compilation decisions

### Implemented in [#3938](https://github.com/skylerberg/strat/pull/3938)

File membership and pending work change independently. The [database](database/tables.strat)
stores them separately in format 122.

| Table | Key | Purpose |
|---|---|---|
| `files` | Package, file | `FileRow.definitions` lists the definition IDs in the file, including proved definitions. |
| `declarations` | Stable key | `DeclarationRow` holds the declaration's syntax kind, visibility, hashes, owner and stage. |
| `pending` | Package, stage, definition ID | An entry records unfinished work. Its value is unit. |

[File synchronization](database/sync.strat) reads the previous file to find
removed definitions. Package export collects IDs while enumerating files.
The separate `listings` table and `Listing` type are gone.

A declared definition needs checking. A checked definition needs analysis.
An analyzed definition awaits proof. A proved definition has no pending
entry. A stage transition updates the declaration and the index in one
transaction. Rechecking identical Core restores the stage from retained
analysis and proof results. Stage transitions leave file membership alone.

The [test runner](program_build/tests.strat) reads cached results by selected
test ID and build. A cache hit still requires the same build configuration,
time limit and hash seed. Only tests without reusable results enter the
test executable.

### Agreed foreign code design, pending implementation

Discovery follows Strat source files. Native compilation groups declarations
by Strat module. The production file and its test companion can change
independently. Both contribute to the same module when present.

| Table | Proposed key | Value |
|---|---|---|
| `foreign_declarations` | Package, Strat file ID | Foreign definition IDs in that file. Omit empty entries. |
| `foreign_digests` | Package, Strat module, target system, profile | One digest per compiled foreign unit. Replace the current per-definition copies. |

Update the sparse index with the file in the same transaction. Include
foreign functions, constants and resource types. Discovery should read
only indexed declarations. Preserve validation of runtime bindings and
manifest requirements even when a declaration emits no C. Preserve the
index through package export and removal.

Use [FileId.production()](core/identity.strat) for the module identity.
The [foreign pass](compilation/foreign_pass.strat) resolves bindings and
resource releases. A module can generate both header adapters and a C
companion translation unit. Their objects form one `ForeignUnit`. Keep
object reuse in the existing C object cache.

Preserve the distinction between checking all foreign code in target
packages and compiling reachable modules for a native executable.
Keep the installed standard library archive and Wasm paths independent
of local C compilation when they need no compiler.

### Open problems

1. **File revision checks.** [Source discovery](driver/sources.strat) reads
   file revisions and hashes before parsing. Decoding a full `FileRow` now
   visits every definition ID on an unchanged run. How can a revision
   check read only file metadata? Measure decoded bytes and definition
   counts on unchanged checks and single-file edits.

2. **Test compilation and invalidation.** When only the standard library
   needs C and no installed archive is available, [tests_need_compiler](driver/root.strat)
   can walk dependencies of every selected test before cache lookup.
   [Program preparation](program_build/preparation.strat) then walks from
   the pending tests. The two root sets can differ. Can we decide which
   compiler identity to validate without the first walk? Separately,
   [invalidation](database/invalidation.strat) walks from changed inputs
   to their users in the previous graph. Which invalidations can share
   a traversal without mixing edge kinds or build filters? Count visited
   edges on full hits, partial hits and misses.

3. **Foreign membership changes.** A removed declaration can still have
   cached dependents. Identify them before replacing its edges. Consider
   adding the old and new module members to the existing invalidation
   seeds in one batch. Decide when to retire digests across builds,
   including when the last compiled member disappears. Test addition,
   deletion, moves between modules and moves between the two files of
   one module. An unchanged effective member set should preserve reuse.

4. **Foreign code and cached tests.** A companion can change without a
   Strat edit. Check the relevant build's digest before accepting a cached
   result. The [native build](program_build/root.strat) combines objects from
   multiple modules. Can a call from one companion to another affect a
   test with no Strat edge to the changed module? Establish the supported
   linkage with a two-module example. If so, compare tracking symbol
   dependencies with conservatively invalidating tests that reach foreign
   code. Include a test that reaches neither module.

5. **Manifest changes.** Removing a required header must produce a
   diagnostic even if a cached object exists. Changing a header's linked
   libraries can change the executable while every object byte stays
   identical. The current digest omits the library list. Decide which
   effective header and link inputs belong in the digest and which
   require revalidation. Cover headers included by companions as well as
   direct bindings. Test a manifest-only library change, an undeclared
   header and an unrelated manifest edit.

6. **Deterministic ordering.** [Adapter generation](foreign/adapters.strat)
   already sorts functions by definition ID and deduplicates sorted
   headers. The module compiler sorts libraries and emits header adapters
   before the companion. Verify that sparse discovery preserves this order
   across file edits and clean builds. Compare generated C and module
   digests for equivalent inputs encountered in different orders.

7. **Dependency loading after proof.** [list_current_kinds](database/graph.strat)
   follows `Reference` edges at `Analyzed` but skips them at `Proved`.
   Before the stage split, proved definitions remained `Analyzed`.
   Check whether a stored proof can now hide a required callee. Exercise
   a reference reachable only through that edge with and without a stored
   proof. Keep executable loading independent of proof-only dependencies.

The [incremental foreign tests](../integration-tests/incremental/foreign.tests.strat)
already cover companion and header edits, changes to signatures, missing
companions and recovery after C compilation fails. Extend these cases.
For each edit scenario, compare the incremental result with a clean run
in both directions. Check which tests reran separately. A count of
recomputed definitions or tests alone gives no bound on database reads
or graph traversal.
