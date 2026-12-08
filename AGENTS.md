# Instructions for agents

## Writing

These rules apply to everything written in this repository: identifiers,
error messages, documents, commit messages, and pull request descriptions.

Do not write comments, in code or in any other tracked file. Nothing
checks a comment against the code, so a comment goes stale. State a
reason, an invariant, or a pitfall in a name, in code that cannot be
misused, or in a test named after the failure it prevents. A rule of the
language belongs in [SPECIFICATION.md](SPECIFICATION.md).

CI rejects a comment in any tracked file with `stage0/tools/comments`.
The tool also rejects a file type whose comment syntax it does not know,
so a new file type cannot bring in unchecked comments.

The reader is a compiler engineer, human or agent. Write what you would say
to one aloud. Clear writing here means precise terms and direct sentences.
It does not mean everyday vocabulary.

1. **Use the standard term.** If compilers, type systems, or programming
   languages have a name for a thing, use the name. Do not describe the
   thing instead. A reader can look up a term. A description has to be
   decoded every time it appears.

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

2. **Keep Truss's own terms.** `view`, `own`, `mut`, `uses`,
   `provide`, capability, and cursor mean what SPECIFICATION.md
   defines. Do not coin more terms. If a new concept needs a name,
   define the name once, where the concept is introduced.

3. **Name the failure that a rule prevents.** Write "this prevents a use
   after free", "a data race", "a deadlock", or "a dangling view". Do not
   only restate the rule in the checker's terms.

4. **State the change with its verb.** A commit title and the first
   sentence of a pull request start with Fix, Add, Remove, Rename, Reject,
   Allow, Move, or Split, followed by the thing changed under its real name.
   - Write "Reject match guards that mutate the scrutinee", not "Lend what
     a match matches while a guard is evaluated".
   - Write "Renamed `a` to `b`", not "`a` is `b`".

5. **Put one idea in a sentence, subject first.** If a sentence has two
   "what …" or "that …" clauses, find the term that replaces one of them.
   Give every pronoun an antecedent in the same sentence or the one before.

6. **Use a table for a mapping.** Renames, before-and-after behavior, and
   comparisons of options are tables. A heading is a label, such as
   "Renamed diagnostic codes", not a sentence.

7. **Name an identifier after what it is.** Prefer the standard noun:
   `scrutinee`, `callee`, `enclosing_loops`, `scope_end`, `may_alias`.
   A diagnostic code names the error: `ownership.data_race`, not
   `ownership.parallel_conflict`. A boolean reads as a predicate:
   `is_zero_size`, `has_break`, `may_fork`, not `zero_size` or `at_once`.

   Do not use a placeholder name. A placeholder says that a value was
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

   A word on this list is fine as part of a longer name that says what the
   value is, such as `found_type` against `expected_type`.

   Do not use a letter where the value has a name: write `builder`, not
   `b`; `cache`, not `t`; `Types.ty`, not `T.ty`. A letter in place of a
   name says nothing about the value, and the next author copies it.

   A letter is the right name where it is the convention, and a longer
   name would read worse:

   | Use | Example |
   |---|---|
   | Mathematics: coordinates, real arguments, counts in a formula | `x`, `y`, `n` |
   | An index in a quantifier or a short loop | `forall i in 0..n`, `i < j` |
   | A module's main type, by the OCaml convention | `type t`, `Cache.t` |
   | A type variable | `'a`, `'value` |
   | A name a published specification gives, so the code reads against it | SHA-2's `a` to `h` |
   | A test's program, where the name stands for nothing | `fn f(x: Int64)` |

   Rename for the reader, not for the rule: a new name must say more than
   the letter did.

8. **Do not copy the style of existing text.** Much of this repository
   describes around standard terms in everyday words. Fix that text; do not
   match it. When you edit a file, fix the vague names and roundabout
   sentences in the part you touch.

Before you commit, reread what you wrote against rules 1 to 7.

## Compilers

Two compilers implement the language: stage0, in OCaml under `stage0/`, and
stage1, in Truss under `stage1/toolchain/`. A change to the language or to
the compiler changes both, so that neither falls behind. Make the change in
stage0 first, since stage0 builds and tests faster, then port it to stage1.

## OCaml

Give every module an `.mli` that exports only what other modules use. The
compiler reports an unused value, type, constructor, or field only when the
interface hides it, so a module without an interface hides dead code. The
entry module of an executable needs none: dune gives it an empty one.

Test through the public interface. A test is not a user for this rule: an
export that only tests read hides dead code from the compiler as surely as
a missing `.mli`. When a test needs an internal value, such as the
database's log of computed units or a printer of an intermediate form,
export that value in a `For_testing` submodule, and only the values the
tests read, never a whole module. CI rejects a use of `For_testing` outside
`stage0/test` and `stage0/tools`.

## Writing tests

These rules hold for the tests of both compilers and of the standard
library.

- **A test states one claim.** It gives a small input and asserts exact
  facts about the result, such as the tokens or a diagnostic's code and
  position. Its name names the behavior it covers.
- **A test is fast and deterministic.** It uses no randomness, no large
  input, and no cases generated by combining options, so every suite can
  run on every change. The stage0 harness prints a test that takes over
  half a second as `slow:`, and such a test is a defect.
- **A test compares no golden file.** A golden file holds a whole dump of
  output, so its test fails when any part of the dump changes and never
  says which fact it meant to check.
- **Fuzzers and benchmarks are tools, not tests.** They are in
  `stage0/tools/` and `stage1/tools/`, and they run by hand. Each problem
  that a fuzzer finds becomes a focused test.
- **A test of a Truss module is in the module.** It goes in a file of the
  module's directory whose name ends in `.tests.truss`, such as
  `standard/http/hpack/hpack.tests.truss` or
  `stage1/toolchain/lexer/lexer.tests.truss`. A test file is a file of its
  module, so its tests can call the module's private definitions, and the
  module exports no definition only for its tests.
- **A test file shares its module's namespace.** A helper's name must not
  repeat a definition of the module: the parser defines `parse_body`, so
  the parser's tests parse statements with `parse_in_function`. A helper
  that several test files call is defined once, in the test file named
  after the module, such as `exchange` in `standard/http/http.tests.truss`.
- **`truss test` caches a deterministic test.** A test that declares at
  most `Panic` and `RunForever` keeps its result until the code it reaches
  changes. A test that declares any other capability runs every time.

### stage0

- **Tests share one checked standard library.** A test creates its
  database with `Support.make_database`, which attaches the standard
  library's package database read-only. Do not give a new database the
  library's sources: the test then checks the whole library again, and
  every such test slows down as the library grows. A test module that must
  be in the standard package, such as one that calls an intrinsic, goes
  through `Support.extend_standard_library`, which checks only the files
  it adds. Only `standard_library_tests` walks the whole library.
- **The standard library ships no test.** The `standard_library` library
  embeds only the source files in `truss`, and `standard_tests` embeds the
  test files for `module_tests`. `standard_library_tests` fails when a
  source file declares a test, since that test would ship in `truss` and
  never run.
- **A test whose only claim is that it passes is written in Truss.** It
  goes in a test file of the standard library, or in a module under
  `stage0/test/codegen/modules/`, which `module_tests` loads as the
  package `example`. A directory there, such as `modules/feature/` or
  `modules/owning/`, tests the code generated for a construct.
  `module_tests` builds the tests of its share into one program, so a new
  test adds no build of its own.
- **A test of a panic is in `modules/library/panics.truss`.** A Truss test
  cannot expect a panic, so `module_tests` expects each test of the module
  `library.panics` to panic with a message that contains the test's name.
- **Write a test in OCaml only for a claim that a passing test cannot
  show:** a diagnostic, the generated code, a reported source location, or
  a whole program's output.
- **A test's Truss source is a fixture file, not an OCaml string.** It is
  in `fixtures/<suite>/<name>.truss` beside the suite. `embed_fixtures`
  compiles each directory of fixtures into the module `Fixtures`, so a
  test names one as `Fixtures.Prover.addition_that_can_overflow`, and a
  missing fixture fails to compile. Text that is not a whole module stays
  in OCaml: a template with a hole that the test fills, a line given to
  the lexer or the parser, or a snippet of one or two lines.
- **Every example in the root documents is tested.**
  `parser_documents_tests` parses it, `documents_tests` checks and proves
  it, and `program_tests` runs its tests. A check against a document, such
  as "SPECIFICATION.md's keyword list matches the lexer's", is a test when
  it states one property.
- **`TRUSS_TEST` selects tests by name.** A test executable runs only the
  tests whose names contain one of the comma-separated parts of its value:
  `TRUSS_TEST=standard.text _build/default/stage0/test/standard_library_tests.exe`.
- **A test does not depend on an earlier test.** `TRUSS_TEST` and
  `TRUSS_TEST_SHARE` run a test without the tests before it. The harness
  restores the environment after each test, so a test sets or unsets the
  variables it needs and does not restore them.
- **A test keeps its share.** `TRUSS_TEST_SHARE=index/count` runs the
  tests whose names hash to `index`, so adding or removing a test moves no
  other test to another share.
- **The standard library's proofs are placed in shares by cost.**
  `standard_library_tests` reads the seconds that each module's proof took
  in CI from `stage0/test/standard_library_seconds.tsv`, and places the
  slowest module first, each in the share with the fewest seconds so far.
  A module missing from the table counts as the median. When a module's
  proof gets much slower or faster, or after modules are added, run
  `.github/scripts/standard_library_seconds.py`, which rewrites the table
  from the latest CI run that passed on `main`.

### stage1

- **The source under test is a string literal in the test.** A raw string
  holds source of several lines. stage0 keeps its source in fixture files
  because an OCaml string of Truss is hard to read; a Truss string is not.
- **A test names a diagnostic by its `diagnostic.Code`,** such as
  `diagnostic.LexerCode.Semicolon`, so a test of a renamed or removed code
  fails to compile instead of failing when it runs.
- **A check crashes with the expected and the actual value.** A failed
  `assert` reports only its line. `support.testing` holds the checks that
  every stage's tests share: `expect_strings`, `expect_codes`, and
  `expect_diagnostic`, which checks a diagnostic's code, its message, and
  the occurrence of the source text where it starts. A test that calls
  them declares `uses Panic`.
- **A test does not widen its package's grants.** A grant in `truss.toml`
  covers the package's code as well as its tests, so a grant added for a
  test lets the package's code use the capability unchecked. A test that
  needs an operation it cannot prove safe, such as an index it cannot
  prove in bounds, checks the condition itself and crashes, as
  `testing.element` does.
- **A test of a whole program is in the `probes` package.** It builds the
  probe's packages in memory, runs the pipeline on them, and selects the
  diagnostics of the passes that its stage0 suite ran: `inference_passes`
  in `inference.tests.truss` selects resolution, imports, interfaces, and
  inference. These tests load the standard library from disk, which needs
  `FileRead` and `Environment` granted to `packages`, and `probes` keeps
  that grant out of every other package.
- **A probe loads the standard library that its stage0 suite loaded.**
  Where the stage0 suite gives the `standard` package a few small files,
  the probe does too. Loading the whole library from disk costs far more,
  most of it in declaring, resolving, and elaborating the library.
- **A probe runs the pipeline once for each source.** Every run parses,
  resolves, and elaborates the whole standard library again. A test that
  asserts several facts about one source checks the source once with
  `check_probe_text` and reads each fact from that frontend, as
  `expect_checked_type` does. It does not bind a copy of the source for
  each helper call.
- **A probe that compares two runs tests no stored result.** The probes
  keep no database between runs, so a stage0 test of a result that is
  computed again after an edit is ported to the database tests of
  `pipeline`, such as `codegen_database.tests.truss`.
- **A probe selects passes as its stage0 suite selected checkers.** stage0
  reports unused definitions and unused parameters under its
  `Package_usage` checker, which `fragment_checkers` leaves out, so stage1
  reports them under `Pass.PackageUsage`, which `fragment_passes` leaves out
  and `package_passes` includes.
- **A check of a package checks its dependencies' test files.**
  `truss check -C stage1/toolchain/driver` checks the tests of every
  package that the driver reaches, but not those of `probes`, which no
  package depends on.
- **A stage0 test whose claim stage1 does not meet is not ported.** List
  it in `stage1/DIVERGENCES.md` with the behavior that differs and a
  verdict: regression, neutral, or enhancement.
- **A ported test checks its claim in stage1's representation.** stage1
  records a node's span as its offset in the file and a syntax error as a
  broken part of its definition. The parser's tests of relative spans
  therefore check offsets in the file, and its tests of error spans check
  broken parts.

## Running tests

CI is the full gate for stage0 and the standard library. It runs every
stage0 test suite and every proof of the standard library on the pull
request merged with `main`. Do not repeat it on the development machine,
which every session shares.

Before you push, run only:

1. `dune build`, and `dune build @fmt` if OCaml changed.
2. The test suites of the libraries that the change edits: for a change in
   `stage0/parser/parser`, the parser's suites. Run a suite as its executable,
   such as `stage0/test/parser_tests.exe`.
3. For a change under `standard/`, the check and the proofs of the modules
   that the change edits, and their tests.
4. For a change under `stage1/toolchain`, `truss test` of each package
   that the change edits, other than `probes`, run by the main checkout's
   stage0 compiler as "Checking stage1 in a worktree" describes:
   `truss test -C stage1/toolchain/lexer` for a change in the lexer.
   `truss test` checks and proves the package, then builds and runs its
   tests. A change under `stage1/` alone skips item 1.

Then push. If CI reports a failure, fix it and push again.

CI tests no stage1 code: it checks stage1's files only for comments. A
change under `stage1/` alone therefore merges without waiting for CI.

- Do not run `dune build @runtest`, `dune test`, or the proofs of the whole
  standard library.
- A change that only alters what compiles, such as a moved module or an
  edited `dune` file, needs the build and nothing else.
- A change to documents alone needs no local check.
- Do not run the tests of `stage1/toolchain/probes` unless the user asks
  for them, even for a change that edits them. At present they take too
  long to run on the development machine.
- CI runs on Linux only. Run a changed sequence of system calls in a loop
  on the development machine as well.

## Building on macOS

On macOS, `/usr/bin/clang` is a shim that runs `xcrun` to find Xcode's
compiler every time it starts, and a build starts one compiler for each unit
that it compiles. Point `TRUSS_CC` at Xcode's compiler, and pass the SDK that
`xcrun` would have chosen:

```sh
export TRUSS_CC="$(xcrun --find clang)"
export TRUSS_CFLAGS="-isysroot $(xcrun --show-sdk-path)"
```

Both variables reach the background `truss` server with every command, and
both are part of the fingerprint that names an object, so changing them never
reuses a stale object. Do not set the SDK through `SDKROOT`: the server keeps
the value it started with, and the fingerprint leaves it out.

## Checking stage1 in a worktree

A change that does not edit `stage0/` builds no stage0 in its worktree.
Check it with the main checkout's compiler, and seed the worktree's
database from the main checkout's database. That compiler wrote that
database, so the first check starts warm.

`truss` keeps a project's results in `.truss/database.sqlite` under the
project's root. The database records a digest of the stage0 sources of the
compiler that wrote it, and `truss` deletes a database that a compiler with
another digest wrote. The digest covers the files under `stage0/`, not where
the compiler was built. The main checkout's compiler is usually built from
an older `stage0/` than a new worktree has, so a compiler built in the
worktree has another digest, and its first check of `stage1/toolchain`
starts cold and proves everything again.

Run this from the worktree's root, before the worktree's first check:

```sh
MAIN="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
TRUSS="$MAIN/_build/default/stage0/driver/truss/truss.exe"
"$TRUSS" check -C "$MAIN/stage1/toolchain/driver" > /dev/null
mkdir -p stage1/toolchain/.truss
sqlite3 "$MAIN/stage1/toolchain/.truss/database.sqlite" \
  "VACUUM INTO '$PWD/stage1/toolchain/.truss/database.sqlite'"
"$TRUSS" check -C stage1/toolchain/prover
```

- The check of `driver` in the main checkout reaches every stage1 package
  and brings the main checkout's database up to date with the code checked
  out there. The first check there is cold and takes about half an hour;
  later ones redo only what changed, such as code pulled into `main`. Its
  diagnostics describe the main checkout, not your change, so the block
  discards them.
- The server commits a check's results only when the check finishes, so a
  copy taken while a check runs in the main checkout lacks that check's
  results. The server runs one request at a time, so the block's check
  waits for one that another session started, and the copy follows the
  commit.
- Copy with `VACUUM INTO`, not `cp`. The source's server holds the database
  open in WAL mode, so a copy of the file alone can miss committed pages or
  contain a torn page. `VACUUM INTO` refuses to overwrite a file, so copy
  before the worktree's first check writes a database of its own.
- The main checkout's compiler can lag `main`'s stage0. A stage1 change
  does not need it current, since it matches the database it wrote.
- A change that edits `stage0/`, or that needs a stage0 change the main
  checkout's compiler lacks, builds its own compiler in the worktree, and
  its first check starts cold.
- Nothing else needs copying. The database stores paths relative to the
  project's root, and `truss` writes `.truss/.gitignore` itself.

## God objects

God objects like `Context`, `State`, or `Environment` destroy encapsulation by
passing large, often stateful, objects through many callers. A signature should
show exactly its parameters, its effects, and its return type. Large god objects
destroy the contract. Our current implementation has many of these and we need
to work to them apart into their logical components. We must not add more values
to them and we must not introduce new god objects.

## Crash messages

A crash message shows what is already in scope. Never add a parameter, a
field, or a lookup to a function so that its crash message can show
more: the message then shapes the signature of every caller. Where no
declaration table is in scope, name a definition by its ID, and render a
type with `types.show_unnamed` or an item with `lowered.show_item_unnamed`.

## Circumventing the proof checker and capability system

Agents MUST never circumvent the proof checker by returning semantically invalid
results from a function to satisfy the proof or capability system. For example,
returning 0 as a sentinel value to avoid a crash is strictly forbidden. Using
saturating math to avoid an overflow is similarly forbidden. Any technique that
degrades the semantic meaning for the program to satisfy a constraint is the
wrong approach.
