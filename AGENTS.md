# Frontend rebuild

The lead agent owns the Core form in `strat/core/` and
`strat/CORE_SYNTAX.md`. Read `strat/CORE.md` and
`strat/CORE_DECISIONS.md` before working on the frontend. The form is
frozen. A contributor must obtain explicit approval from the lead
before changing a variant, field, identity, invariant or meaning.
This includes changing the syntax document. Do not work around the
form with a parallel tree, an interface projection, a side table of
missing semantics or a conversion layer.

The lead should deny changes by default. A proposal needs a minimal
Strat program or a consumer obligation that the approved form cannot
represent, evidence from the relevant passes, and the smallest correction.
Convenience, an old interface or a failing migration test is insufficient.
Continue independent work while the lead reviews the evidence.

One agent implements a vertical slice at a time. Independent reviewers
audit correctness, simplification and regression coverage. Preserve
name resolution, invalidation and the released compiler as the bootstrap.
Replace consumers at their use sites. Do not restore the retired checker
or use its output as an input. Test changes require a named language
decision and the exact claim being retired or replaced.

# Instructions for agents

## Writing

These rules apply to everything written in this repository: identifiers,
error messages, documents, commit messages, and pull request descriptions.

Do not write comments, in code or in any other tracked file. Nothing
checks a comment against the code, so a comment goes stale. Instead make the
code readable without the need of comments.

This is compiler engineer and you should assume familiarity with compiler and
programming language theory topics.

1. **Use the standard term.** If compilers, type systems, or programming
   languages have a name for a thing, use the name.

   | Do not write | Write |
   |---|---|
   | what a match matches | the scrutinee |
   | what a call calls | the callee |
   | the function the lambda is written in | the enclosing function |
   | the view leaves the function | the view escapes |
   | what ends with the function | a value whose lifetime ends at return |
   | the two may be the same elements | the two may alias |
   | show them apart | prove them disjoint |
   | two tasks wait for each other's turn | deadlock |
   | given a value again | reinitialized |
   | worked out from | derived from, inferred from |
   | whatever its type parameters stand for | for every instantiation |
   | code that does not run | unreachable code |
   | what the loop has spent so far | the loop's cost so far |
   | what the callee promises | the callee's postcondition |
   | what they read, what the change reaches | their dependencies, the change's dependents |
   | what the method borrows | the borrowed place |
   | what the code means | the code's semantics |

   "What the X does" in place of a noun is the commonest form of this
   failure. When a sentence needs one, find the term it stands for.

2. **Keep Strat's own terms.** `view`, `own`, `mut`, `can`,
   `provide`, capability, and cursor mean what GUIDE.md
   defines. Do not coin more terms. If a new concept needs a name,
   define the name once, where the concept is introduced.

3. **Put one idea in a sentence, subject first.** If a sentence has two
   "what …" or "that …" clauses, find the term that replaces one of them.
   Give every pronoun an antecedent in the same sentence or the one before.

4. Do not use a placeholder name. A placeholder says that a value was
   produced, not what the value is, so it fits every binding and spreads
   from one function to the next. These are placeholders:

   | Placeholder | Name the value instead |
   |---|---|
   | `found` | `place`, `matches`, `index`, `has_break` |
   | `made` | `fresh`, `outlined`, `call` |
   | `taken` | `arguments`, `arity`, `consumed` |
   | `kept` | `retained`, `prefix_length` |
   | `given` | `supplied_options`, `call_facts` |
   | `within` | `with_scope`, `is_inside`, `in_range`, `parent` |
   | `around`, `turns`, `go`, `aux` | the noun or verb for what it is, such as `scope_depth` or `scan` |

   Do not use a letter where the value has a name: write `builder`, not
   `b`; `cache`, not `t`.

   A letter is the right name where it is the convention, and a longer
   name would read worse:

   | Use | Example |
   |---|---|
   | Mathematics: coordinates, real arguments, counts in a formula | `x`, `y`, `n` |
   | An index in a quantifier or a short loop | `forall i in 0..n`, `i < j` |
   | A name a published specification gives, so the code reads against it | SHA-2's `a` to `h` |
   | A test's program, where the name stands for nothing | `fn f(x: Int64)` |

## The compiler

The compiler is written in Strat, in `strat/`, and compiles
itself. `install.sh` installs its latest release, and
[README.md](README.md) says how the release builds the compiler of a
checkout. Always build the compiler with the release profile (`strat build --release` or `strat install`); a development build of the compiler runs much slower during local testing. After cutting a release you should install it locally. If asked to cut
a release, tag main without waiting for CI running on merges to finish.

## Writing tests

These rules hold for the tests of the compiler, the standard library, and
the tools.

- **A test states one claim.** It gives a small input and asserts exact
  facts about the result, such as the tokens or a diagnostic's code and
  position. Its name names the behavior it covers.
- **A test is fast and deterministic.** No randomness, no large inputs,
  and no cases generated by combining options.
- **No golden files.** A golden file holds a whole dump of output, so
  its test fails when any part of the dump changes. Instead test the property
  the test asserts directly.
- **Fuzzers and benchmarks are tools, not tests.** They go in
  `tools/`, and they run by hand. Each problem that a fuzzer finds
  becomes a focused test. Do not fuzz unless you are asked to directly.

### Tests of the compiler

- **The source under test is a string literal in the test.** A raw string
  holds source of several lines.
- **A test names a diagnostic by its `diagnostic.Code`,** such as
  `diagnostic.LexerCode.Semicolon`, so a test of a renamed or removed code
  fails to compile instead of failing when it runs.
- **A check crashes with the expected and the actual value.** A failed
  `assert` reports only its line. `support.testing` holds the checks that
  every stage's tests share: `expect_strings`, `expect_codes`,
  `expect_diagnostic`, `expect_start`, and `expect_start_at_occurrence`.
  `expect_diagnostic` checks that a stage reported one diagnostic, with the
  expected code and a clean headline, and returns the diagnostic.
  `expect_start` checks that a lexer or parser diagnostic starts at the
  first occurrence of a source text, and `expect_start_at_occurrence`
  checks a later occurrence. Do not assert diagnostic message wording in
  compiler-pass tests; assert `diagnostic.Code`. A test that calls these
  checks declares `can panic`.
- **A dependency or a grant that only tests need is in
  `[test-dependencies]`.** A grant in `[dependencies]` covers the
  package's code as well as its tests, so a grant there that only a test
  needs lets the package's code use the capability unchecked. The
  `unused-dependency` lint of `strat-lint` reports each one.
- **A test of a whole program is a file or project directory under `integration-tests/`.**
  `integration-tests/runner/` discovers every `.strat` file (single-file test)
  and every directory containing `strat.toml` (multi-file test) under
  `integration-tests/`, always checks and proves it against the full standard
  library, and compiles and runs every test under `integration-tests/codegen/`.
  It builds and runs every test under `integration-tests/wasm/wasi/` and
  `integration-tests/wasm/browser/` for that WebAssembly target instead of the
  host. Expected diagnostic codes are encoded as dash-separated prefixes before
  the `snake_case` test name (for example
  `prover.termination-infinite_recursion.strat` or
  `capabilities.not_granted-dependency_clock/`); no prefix expects zero
  diagnostics. A test that runs, under `codegen/` or `wasm/`, takes no prefix.
  Keeping integration-test execution in `integration-tests/runner/`
  keeps disk standard-library grants out of every compiler package.
- **A WebAssembly test runs its `test` blocks, its `main`, or a check module.**
  Without a check module, the runner runs the `test` blocks, or the `main` of a
  WASI program, in the host of `strat test` and `strat run`. A claim about the
  module's output or about its JavaScript caller needs a project directory with
  a check module, `check.mjs`. The runner builds the `main` of a WASI program or
  the `[browser]` library, and runs `node check.mjs <module>` once for each
  profile. Exit status 0 passes the test. `<module>` is the absolute path of the
  `.wasm` file, in a temporary directory that the check can write to. The loader
  and the declarations of a browser library are beside it, with the extensions
  `.mjs` and `.d.mts`. These tests need a `node` on `PATH` with WebAssembly JSPI,
  such as Node.js 26, and the runner refuses to start them without one.
- **An integration test asserts the behavior of a Strat program.** It checks
  either that a program passes (and runs, under `integration-tests/codegen/`
  or `integration-tests/wasm/`)
  or that it fails with specific diagnostic codes, so it holds across every
  refactoring that preserves the language. A test that reads core, MIR, the
  call graph, a solver query, emitted C, panic locations, backtraces, or build
  refusals is a unit test of the package that owns the structure (or of
  `pipeline`, where `refusals.tests.strat` and `runtime_behavior.tests.strat`
  check and run against a stub of the standard library). The backtrace that a
  WebAssembly module writes is the exception: a check module asserts its text.
- **A defect without a fix is an integration test under
  `integration-tests/known-defects/`.** The test states the behavior that the
  compiler should have, at the path it will have in the suite. The runner
  skips `known-defects/`, so CI does not run it. A fix moves the test to that
  path under `integration-tests/`.
- **An integration test adds no file to the `standard` package.** An
  integration test is a program in a package of its own that depends on the
  prebuilt standard library. A rule that only code in `standard` can reach,
  such as the obligation of a call of an intrinsic, is a unit test of the pass
  that enforces it, as in `strat/prover/lowering/intrinsics.tests.strat`.
- **A test of the result of an edit is an edit sequence.** Each other
  integration test clears its worker's database of every package but `standard`
  before checking, so it cannot compare two runs. An edit sequence is a
  directory under `integration-tests/edits/check/`, whose steps run
  `strat check`, or under `integration-tests/edits/test/`, whose steps run
  `strat test`. `0-start/` holds the first version of a project. Each later
  step is a unified diff of the version before it, such as
  `1-resolve.unknown_module-the_dependency_is_removed.diff`. The name of a step
  states the diagnostic codes that the step expects, as the name of an
  integration test does. `failed.reads_a_value` states that the test
  "reads a value" fails. A line such as `strat check -C library` before the
  diff replaces the step's command, and a step without a diff changes no file.
  The runner runs the `strat` executable that `STRAT_COMPILER` names on the
  steps in one database, and requires each report to equal the report from an
  empty database. It visits the versions forward, backward, and forward again,
  so a dependency that one edit loses fails a later step. A new kind of
  dependency, or a fix of a result that only a stored database gets wrong, adds
  a sequence there. `integration-tests/incremental/` holds the comparison and
  the scenarios that generate their sources. A test of which definitions an
  edit computes again, or of a stored row, is in the database tests of
  `pipeline` or `database`, such as `codegen_database.tests.strat`.
- **A check of a package checks its dependencies' test files.**
  `strat check -C strat/driver` checks the tests of every
  package that the driver reaches.
- **A fix of a known regression adds its test.** `strat/REGRESSIONS.md`
  lists the claims of the retired OCaml compiler's tests that the compiler
  does not meet. A fix adds a test of the claim and removes its entry.
- **A test of a span checks the compiler's representation.** The compiler
  records a node's span as its offset in the file and a syntax error as a
  broken part of its definition. The parser's tests of relative spans
  therefore check offsets in the file, and its tests of error spans check
  broken parts.

## Running tests

CI is the full gate. It builds the compiler with the latest release. With that
compiler it proves the standard library and the compiler, and runs the tests of
the standard library, the compiler, and the integration tests. It checks,
proves, and tests each `strat` block of the Markdown documents at the root of
the repository and in `site/` as a package of its own. The Tools workflow
covers `tools/`, without proofs. A pull request runs the tests of each tool
that it changes, and one that changes `strat/` checks every other tool. A push
to `main` that changes either runs the tests of every tool. Do not repeat CI on
the development machine, which every session shares.

Every build of the compiler proves it. The latest release proves the compiler
against the release's standard library, and the compiler that the release
builds proves it again against the checkout's. A proof in `strat/` therefore
holds under both provers and both libraries: it may rely on a fact of the
standard library only once a release states that fact.

Before you push, run only these, from the root of the repository, with the
installed release of `strat`. `strat` uses the standard library installed
beside it, unless the project is the standard library itself:

1. For a change under `standard/`, `strat test --skip-proofs` of the package
   with the test files of the modules that the change edits:
   `strat test -C standard --skip-proofs json.tests.strat`
   for a change in `standard/json.strat`. It checks the standard library and runs
   the tests of those modules. The compiler proves the standard library only
   as a whole, so CI proves it.
2. For a change under `strat/`, `strat test` of each package that the change
   edits: `strat test -C strat/lexer`
   for a change in the lexer. `strat test` checks and proves the package,
   then builds and runs its tests.
3. For a change to a tool, `strat test` of the tool:
   `strat test -C tools/strat-lint` for a change in `tools/strat-lint`.
4. For a change to a `strat` block of a document,
   `strat run -C tools/strat-doctest -- *.md site/*.md` and then
   `strat test -C _build/doctest`. The first writes
   each block as the `root.strat` of a package named after its document and
   the line of its opening fence. A diagnostic at line N of
   `guide_line_129/root.strat` is at line 129 + N of GUIDE.md.

For a change to what the database stores or invalidates, also run the
incremental tests with a compiler built from the checkout, which
`STRAT_COMPILER` names. Without it, they test the `strat` on `PATH`:

```sh
export STRAT_COMPILER="$PWD/_build/toolchain/bin/strat"
strat test --skip-proofs -C integration-tests/incremental
_build/toolchain/bin/integration-tests integration-tests/edits
```

If the change needs a feature that the release lacks, or a document's block
needs a change to the standard library, build the compiler into
`_build/toolchain` as [README.md](README.md) describes and run the tests with
`_build/toolchain/bin/strat`.

Then push. If CI reports a failure, fix it and push again.

- Do not run the proofs of the whole standard library.
- A change to documents that edits no `strat` block needs no local check.
- Each `strat` block must check, prove, and pass its tests as a package by
  itself. Show part of a program, or code that the compiler rejects, in a
  `text` block. A page of the site shows code that the compiler rejects in a
  ```` ``` {.strat .rejected} ```` block, which pandoc highlights and
  strat-doctest skips, beside the diagnostic that `strat check` reports.
- Do not run the full `integration-tests/` suite on the development machine
  unless the user asks for it; run only the specific test files or directories
  a change touches with `integration-tests/runner/`, and let CI run the full
  suite.
- CI runs on Linux only. Run a changed sequence of system calls in a loop
  on the development machine as well.

## Building on macOS

On macOS, `/usr/bin/clang` is a shim that runs `xcrun` to find Xcode's
compiler every time it starts, and a build starts one compiler for each unit
of foreign code that it compiles. Point `STRAT_CC` at Xcode's compiler, and pass the SDK that
`xcrun` would have chosen:

```sh
export STRAT_CC="$(xcrun --find clang)"
export STRAT_CFLAGS="-isysroot $(xcrun --show-sdk-path)"
```

Both variables are part of the fingerprint that names a compiled object, as are
`SDKROOT` and the variables that name directories of headers, such as `CPATH`,
so changing them never reuses a stale object.

## The code database

`strat` keeps the results of each workspace in a database of its own. A
workspace is a project's root, or a program that is one file. The database is
`code.db` in a directory under `_build/database/`, in the project's root or
beside the file, so removing a worktree removes its databases. The directory is
named after the workspace, the path of the compiler, and the versions of the
compiler and the standard library. A command that creates a database removes
those of the other versions, so a rebuilt compiler replaces its database.

The database holds one version of each package, keyed by the hash of each
definition's path, and an edit changes it in place. The check of an edit
invalidates only the declarations that depend on the edit.

Each database has a pointer, a file that contains the database's path. A command
writes the pointer of the database that it opens, so the latest pointer names
the database that was used last. The pointers of a project are in one directory
for each pair of versions, under `~/Library/Application Support/strat/pointers/`
on macOS, and under `strat/pointers/` in `$XDG_DATA_HOME`, else in
`~/.local/share`, on Linux. A project is a set of package names, so the worktrees
of a repository share one.

A new workspace follows the pointers of its project from the latest, removes
each one whose database is gone, and starts from a clone of the first database
that exists. Without one, it starts from a clone of `standard.db`, which a
release installs beside the standard library, and else it starts empty. A clone
shares its blocks with its source on a file system that supports copy-on-write,
such as APFS, so a new worktree reuses the results of its siblings without
copying them. No two workspaces share a lock.

`STRAT_DATABASE` names a directory to hold every database and the pointers
instead.

The compiler version is the path, size, and modification time of the
`strat` executable, or `STRAT_COMPILER_VERSION` when it is set.

`strat/database` defines the tables over the interface of `strat/kv`. A
transaction changes every table or none. `STRAT_KV_BACKEND` selects the store:
`lmdb`, the default, or `cow`, the B+tree of `strat/kv`. The two have different
file formats, so a prebuilt `standard.db` opens only with the store that wrote
it.

You do not need to use a fresh database unless you are debugging a database
related issue. Always making a fresh database is just wasting system resources.

## The object cache

`strat` keeps the objects of foreign code in one directory for each
user, `~/Library/Caches/strat/objects` on macOS and `strat/objects` under
`$XDG_CACHE_HOME`, else under `~/.cache`, on Linux. An object is
named after the digest of its C source, the C compiler, and the flags, so every
checkout, worktree, and release shares it. The object of a unit whose inline
assembly reads a file is not kept, because the C compiler does not report that
file.

A command that builds marks each object that it reuses as used. At most once
an hour it evicts the least recently used objects beyond the cache's
capacity, and it never evicts an object used within the last hour. It also
removes the directory of a compilation that was interrupted.

## The native solver

`STRAT_SOLVER` selects what proves a query:

- `native-fast`, the default, runs the solver of `prover.solver.native` first and
  sends the queries that it does not decide to Z3. It refutes a query only with a
  counterexample that evaluates every fact of the query to true and its goal to
  false.
- `native` sends no query to Z3, so its diagnostics show what the native solver
  cannot prove.
- `z3` sends each query to Z3.
- `differential` runs both on each query, and fails when one proves a query
  that the other falsifies. With `STRAT_SOLVER_STATS`, it writes the answers and
  times of each instead of the census below. Run it on a change to the native
  solver, with an empty `STRAT_DATABASE`.

A query that the native solver proves and Z3 leaves undecided is not an error,
but it can be a sign of an unsound proof. Look at each one.

## Solver statistics

`STRAT_SOLVER_STATS=<path>` makes a command that proves write a census of the
queries that reached the solver. The file holds tab-separated rows, one for
each combination of query kind, budget, outcome, and theory fragments. A row
sums the sizes of its queries and the time spent on them. `repeated` counts
queries whose rendered text occurred earlier in the run. `render_us` is the
time of one rendering to SMT-LIB, measured apart from `solve_us`.

A query reaches the solver only when its definition has no stored proof, so set
`STRAT_DATABASE` to an empty directory to measure a whole package.

## God objects

God objects like `Context`, `State`, or `Environment` destroy encapsulation by
passing large, often stateful, objects through many callers. A signature should
show exactly its parameters, its effects, and its return type. Large god objects
destroy the contract. Our current implementation has many of these and we need
to work to them apart into their logical components. We must not add more values
to them and we must not introduce new god objects.

## Crash messages

Never add a parameter, a field, or a lookup to a function so that its crash
message can show more: the message then shapes the signature of every caller.

## Circumventing the proof checker and capability system

Agents MUST never circumvent the proof checker by returning semantically invalid
results from a function to satisfy the proof or capability system. For example,
returning 0 as a sentinel value to avoid a crash is strictly forbidden. Using
saturating math to avoid an overflow is similarly forbidden. Any technique that
degrades the semantic meaning for the program to satisfy a constraint is the
wrong approach.

State the failure instead:

- `requires`, when the caller must guarantee the bound.
- `checked_*` or an `if` guard, when the failure is part of the result.
- `can panic unless <bound>`, when a crash is the right outcome. Callers that
  prove the bound need no `panic`.

Saturating or wrapping arithmetic is right only where the specification that
the code implements defines it, such as a hash function or a checksum.

A loop to a fixpoint runs until nothing changes, not for a guessed number of
rounds. When the checker cannot prove that it terminates, declare
`run_forever`.

## Compiler layering

We are building a pipeline compiler, NOT a demand-driven compiler. A later layer
in the compiler should never make queries back to earlier layers. Layers are
meant to be strictly separated.
