# File modules

The [guide](../GUIDE.md) describes the source layout and visibility rules.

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

## Module paths and test layout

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
tests of its module.
