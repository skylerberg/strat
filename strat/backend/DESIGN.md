# Native backend

This tree compiles MIR to machine code without a C compiler. It shares no
code with `codegen`, so either tree can be deleted without editing the other.
Each package's types and public functions are final enough to implement
against. A body that is `todo` is unimplemented.

```text
MIR ─► lowering ─► ssa ─► optimization ─► ssa ─┬► arm64  ─┐
          │                    ▲               ├► x86_64 ─┼► object ─► linker ─► image
 instances, layout,        relations           └► wasm   ─┘
 convention, regions,
 structural, data, foreign
```

## Rules

1. Only `instances`, `lowering`, `foreign`, and `build` import a package of
   the compiler. Every other package depends on `standard` and on `backend`
   packages.
2. No package receives a grant of `Panic` or `RunForever`, except in
   `[test-dependencies]` and for `interpreter`, which only tests use.
3. A public function takes exactly the values it reads. No type is named
   `Context`, `State`, or `Environment`.
4. A target is a value that `build` matches once. A package other than
   `build`, a generator, `image`, and `foreign` never names an architecture.
5. The backend assumes that every contract is proven. A program built with
   `--skip-proofs` whose contracts are false has no defined behavior.
6. A search is untrusted and its checker is trusted. A pass returns an
   `ssa.Draft`, and only `ssa.check` constructs an `ssa.Function`. The register
   allocator returns a `Proposal`, and only `registers.check` constructs an
   `Allocation`. A rejected result is replaced by a correct slower one and
   reported as a `Defect`.

## Memory in SSA

A function partitions the memory that it accesses into regions. Two distinct
regions of a function are disjoint. The contents of a region are an SSA value
of type `Contents(region)`, so memory needs no separate analysis.

| Step | Contents |
|---|---|
| `Load` | Reads one contents value |
| `Store`, `Copy` | Consumes the contents and defines the next |
| `Allocate` | Defines the first contents of a fresh region |
| `Adopt` | Moves contents to another region, when an owner stores an owned pointer |
| `Free` | Consumes contents and defines none |
| `Call` | Reads, writes, consumes, and creates contents, listed separately |

- **Regions come from ownership.** `regions.partition` receives the access
  paths of a function. A path steps through fields, owned pointees, and
  elements, so memory reached through one `mut` parameter is disjoint from
  memory reached through another at every depth. When a returned view can
  borrow from two places, the partition merges their regions.
- **`External` is a region.** Input and output, a panic, and divergence write
  its contents. No instruction carries an effect flag.
- **One rule decides liveness.** A step is dead when nothing uses its outputs
  and it consumes no contents. `Return` and `Unreachable` use the contents
  that outlive the function. Dead store elimination is this rule.
- **Contents are linear.** At each point a region has one current contents
  value, and a step can name only that one. `ssa.check` rejects a stale name.
- **Loads move up and never down.** A load is a pinned step. It can move to
  any point that its address and contents dominate, which needs no alias
  analysis. Loop-invariant loads follow from the same rule.
- **Locks and tasks need no construct.** A lock creates the contents of the
  shared region and an unlock consumes them. Opening a task group consumes
  the contents that its tasks write, and the join creates them.
- **Calls cross partitions by footprint.** A `Signature` states its footprint
  over parameters. The caller expands it to its own regions with
  `Partition.list_overlapping`, because the two partitions can differ.

## Proven facts in SSA

`Refine` defines a new value equal to its input with a narrower range or a
known dereferenceable extent. An operation whose safety rests on a proof takes
the refined value. A division takes a refined divisor, and an indexed access
takes a refined address. `Refine` is pinned below the branch that justifies
it, so no dependent operation can move above that branch.

Arithmetic wraps. An operation has no flag for overflow, because the refined
range of its operands carries that fact.

Pure operations have no block. `Builder.compute` returns the existing value
for an equal operation, so common subexpressions never exist. A generator
places each pure operation at its uses.

## Evidence

`interpreter/lowered_functions.tests.strat` holds five functions lowered by
hand. The interpreter executes them and rejects a step that names stale
contents.

| Function | Claim |
|---|---|
| `List.push` | Growth reallocates, and `Adopt` moves the elements to the new buffer |
| Sum of a nested row | A store through one parameter leaves the row's header load outside the loop |
| Locked read | A load after the unlock is stale |
| Task group | A load between the spawn and the join is stale |
| Guarded division | A refinement above its guard is false |

## Incremental builds

`build` stores the result of each stage by symbol, stage, and configuration.
A stage whose inputs have an unchanged digest is skipped, and a stage whose
output has an unchanged digest does not invalidate its consumers.

A declared footprint comes from a signature. An inferred relation comes from a
body. A development build uses only declared footprints, so an edit of a body
recompiles the instances of that function and nothing else. A release build
also uses the four relations of `relations`. Each is stored separately, so a
changed escape does not invalidate a consumer of a range.

## Work packages

A package can be implemented against the interfaces of the others. "Needs"
lists the packages whose implementation its tests call.

| Work package | Needs | Complete when |
|---|---|---|
| `meaning` | | Every operation evaluates, and its postcondition states its result |
| `ssa` | | `check` accepts the hand-lowered functions and rejects one draft per `Violation` |
| `layout`, `convention` | | Fields do not overlap, niches encode every variant, and the postconditions prove |
| `registers` | | `check` proves `is_valid`, and `spill_everything` always passes it |
| `object`, `linker`, `schedule` | | A change patches only its fragments and their referrers, with a cost bound that states so |
| `image` | `linker` | The host loads and runs an image in each format |
| `foreign`, `runtime` | | Every libc function and binding has an entry, and the runtime library builds |
| `store` | | The SQLite implementation and `MemoryArtifacts` pass the same tests |
| `regions` | | Partitions are disjoint, and every access has a region |
| `rules` | `meaning` | Every rewrite has a theorem over `meaning` |
| `relations` | `ssa` | Recursive groups reach a fixpoint with a proven measure |
| `optimization`, one per module | `ssa`, `meaning` | Each pass preserves the interpreter's result on the hand-lowered functions |
| `structural`, `data`, `sites` | `layout`, `ssa` | Drop, copy, equality, order, and hash run in the interpreter |
| `arm64` | `registers`, `ssa` | The hand-lowered functions run as machine code |
| `x86_64` | `registers`, `ssa` | The same, on Linux |
| `instances`, `lowering` | `layout`, `regions`, `structural` | Real MIR runs in the interpreter |
| `build` | all of the above | `integration-tests/codegen/` passes through the driver |
| `wasm` | `ssa` | Deferred until a native target passes the integration tests |

`ssa.check` and `meaning` come first, because most tests call them.

## Open decisions

- **Runtime.** The scheduler is already Strat code. The rest, such as signal
  handlers and context switches, is C, and several bindings read C structures
  and macros. The proposal is one dynamic library, compiled from C when a
  release is built, that exports those operations as functions. A user then
  needs no C compiler, and the linker reads no foreign object file.
- **Element disjointness.** All elements of a buffer share one region. The
  proof that two indices differ is not yet represented.
- **Vectors.** SSA has no vector type.
- **Pass correctness.** `ssa.check` proves that a draft is well formed. It
  does not prove that a pass preserves behavior. Only the rules of `rules`
  carry that proof, and the interpreter tests the rest.
