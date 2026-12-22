# File modules

This document records the target language rules. The [guide](../GUIDE.md)
describes the current compiler. The path conventions and migration below
are proposals.

## Language rules

- Each production file defines exactly one module. Each module has one
  production file. A file may declare several types. Directories organize
  module paths and contribute no declarations.
- A reader can account for every unqualified name from the file's lexical
  bindings, its own declarations and the prelude. Sibling files introduce
  no names. The prelude retains its reserved names.
- Each file declares its own imports. A `use` names a module and introduces
  one qualifier, optionally through `as`. Access imported declarations
  through that qualifier. Keep receiver syntax for methods. Imports do
  not introduce bare declarations or propagate to other files. There are
  no wildcard imports or re-exports. Modules in a package may still import
  each other cyclically.
- An unmarked declaration is private to its file, with the test access
  described below. `internal` exposes a declaration to the package.
  `public` exposes it to clients. Keep the existing `public opaque`
  representation boundary and the restrictions on public signatures.
- The type's defining file owns its variants, associated constants,
  methods and capability implementations. Refinements and variant
  receivers share the carrier's method namespace. Only the carrier's
  file may declare those methods. Another file may define a refinement
  under the existing refinement rules. It gains no right to add methods.
- The implementing type and capability identify one implementation.
  Importing a module cannot add candidates to method or implementation
  lookup. Use a local wrapper to implement a capability for a foreign type.
- A companion `point.tests.strat` can see the private declarations of
  `point.strat`. It declares its own imports. Production code cannot see
  test declarations or imports. A test file cannot extend a production
  type or add names to its production namespace.

## Acceptance criteria

Adding a file at a fresh module path cannot change the resolution,
visibility, inferred types, selected implementations or proof obligations
of previously valid production declarations. A new file may itself fail
to compile. A path collision is a project layout error. Adding a companion
can add tests without changing production semantics.

Exercise the following cases with a fresh database and after an edit.

- Give two sibling files the same private function name. Each file calls
  its own function. An unrelated caller retains its cached result.
- Move a helper to a sibling. The original bare call fails. An explicit
  import and qualified call succeed when visibility permits.
- Add a method, associated constant or capability implementation outside
  the owner's file. Diagnose the new declaration regardless of file order.
  The original owner's declarations retain their identities.
- Check that a companion can call a private helper, a sibling cannot, and
  a production file cannot use a test import. Reuse test names in distinct
  modules. Check the scope of `test provide` independently of production.
- Rename a file. The old import fails, the new import resolves, and the
  cache cannot supply declarations under the old path.

## Proposed paths and test layout

Give each logical path one spelling. In package `geometry`, use
`root.strat` for `geometry`, `point.strat` for `geometry.point` and
`plane/line.strat` for `geometry.plane.line`. Reserve the stem `root`
at the package root. A directory can contain child modules without a
parent source file. `plane.strat` and `plane/line.strat` can coexist.
Keep `main` in the root module and keep standalone files usable as
single-file programs.

Pair companions by stem. For suites split across many files, keep private
tests with the owner. Give tests of public or internal APIs their own
test-only modules with explicit imports. Scope a test provider to the
tests of its module. Decide the root filename and the treatment of
unpaired test files before rewriting paths.

## Bootstrap plan

CI uses the installed release and its library to build the checkout's
compiler and integration runner. The resulting compiler checks the
checkout with the checkout's library. Both compilers must agree on module
identities for the migrated sources. The two libraries must expose every
path, signature and contract used by the bootstrap sources.

### 1. Prepare the source with the current compiler

Use a directory per intended module while the compiler still reads
directory modules. Keep one production file per directory. For example,
move the body checker from `pipeline/inference.strat` to
`pipeline/inference/inference.strat` in the compiler tree. Expose the
cross-file entry points as `internal`. Callers import `pipeline.inference`
and call `inference.check_bodies`. Cyclic imports within a package allow
this split without changing the package graph.

Move methods and implementations home before separating files. A helper
that needs no receiver can remain a function in its own module. Keep
private helpers with their owner where practical. Review each increase
in visibility. Preserve existing standard library paths used by the
compiler, including well-known types and methods. For example, moving
`Deque` methods into the file defining `collections.Deque` preserves its
identity. A new standard library API needed by the compiler must ship
before bootstrap sources start using it.

Inventory imports, declaration owners and private references using
resolved definitions. A migration tool should compare the bindings
before and after each move, allowing the planned path changes. Include
the compiler, standard library, tools, test helpers and generated projects.
Pilot one package before applying the rewrite across the repository.

### 2. Ship one compatibility release

Teach the compiler to read the new layout while it can still build the
old checkout. Use an explicit temporary opt-in per source root, including
the separately loaded standard library. One possible implementation is
a marker file at the package root. If we use a marker, teach source
discovery, generated fixtures and release packaging to carry it. The
standard library has no ordinary package manifest and the release script
currently copies only production source files. Select the layout once
during project loading. Include it in cache identity. Never probe for a
missing symbol in the other layout.

Share one path mapping between [project loading](packages/project/project.strat)
and [standard library loading](packages/standard_sources/standard_sources.strat).
Exercise both loaders, the integration runner, generated projects and the
release archive in CI. Update library discovery and installation to
recognize the future `standard/core.strat` path before shipping an archive
with that path. Publish and install the compatibility release while the
checkout still uses the old layout.

### 3. Move files without changing logical names

With the compatibility release installed, change each prepared package
to file modules. Move `pipeline/inference/inference.strat` to
`pipeline/inference.strat`. The import stays `pipeline.inference`.
Move companions with their owners. Switch a whole package at a time.
Keep integration fixtures, project generators, documentation examples
and tool path handling consistent with the layout they target.

Move the standard library with the same path preservation rule. Verify
the installed archive and the checkout sources separately. Update
hard-coded paths in [the installer](../install.sh), the
[bootstrap cache key](../.github/actions/strat-bootstrap/action.yml) and
[Strat Diff](../tools/strat-diff/layout/layout.strat).
Rebuild archives and invalidate incompatible database payloads.
Run the bootstrap build, self-build, proofs, tests and release smoketest
before retiring the old layout.

### 4. Remove the transition

Once all inputs use file modules, delete directory namespace assembly,
the legacy path calculation and the compatibility selector. Keep the
opt-in on disk while the installed compatibility release still needs it
to build the compiler. The strict compiler ignores it. Publish and install
the strict release, then remove the temporary files and remaining installer
fallbacks. Update the guide and project templates. Verify the strict
release can build a clean checkout without migration settings.
