# Stage 1

This directory holds stage1, the Truss toolchain written in Truss, and the
programs that compare it with stage0. The comparison covers the front end:
the lexer and the parser, with their diagnostics.

| Path | Contents |
|---|---|
| `toolchain/` | A Truss project: the toolchain, one package per directory |
| `compare/` | The comparison program in two implementations: `compare.ml` prints stage0's results, and the Truss package `compare` prints stage1's, in the same formats |
| `compare.sh` | Builds both implementations and compares their output on every `.truss` file in the repository |
| `tools/benchmark.py` | The standard benchmark of the two implementations |
| `tools/run_tests.sh` | Runs `truss test` on each package of `toolchain/` that has a test file |
| `DIVERGENCES.md` | The stage0 tests whose claims stage1 does not meet, and whether each difference is a regression |
| `tools/find_unused_definitions.py` | The definitions of `toolchain/` that the `main` functions of `toolchain/` and `compare/` cannot reach, and the variants of reachable types that no reachable definition constructs |
| `tools/` | Generators of `lexer`'s table of forbidden characters and of mutated copies of the corpus |

The Truss package `compare` is a project of its own. Its `[paths]` gives the
directories of the packages in `toolchain/` that it reaches:

| Package | Contents | Dependencies |
|---|---|---|
| `support` | Source text and spans in `support.source`, diagnostics and their codes in `support.diagnostic`, and the toolchain's other shared modules | None |
| `token` | Tokens, and the tables of names, numbers, and string literals that they index | `support` |
| `syntax` | The syntax tree, and `syntax.printer`, which prints it in the format of `stage0/test/syntax_print` | `support`, `token` |
| `lexer` | The lexer, with its insertion of line breaks and closing brackets | `support`, `token` |
| `parser` | The parser, with its precedence and context checks | `support`, `syntax`, `token` |

`truss build` in `compare/` writes the program to `compare/compare`.

The lexer and the parser are independent: `lexer.lex` returns a
`token.Lexed`, and `parser.parse` takes one.

Both executables take the same commands:

| Command | Output |
|---|---|
| `print FILE...` | The syntax tree of each file that has no diagnostic. For any other file, the code and span of each diagnostic, and the span of each of its notes |
| `tokens FILE...` | The tokens of each file, with their spans, then the code and span of each of the lexer's diagnostics, and the span of each of its notes |
| `time ROUNDS FILE...` | For each file, the best time in nanoseconds of lexing it and of parsing its tokens over `ROUNDS` runs, then the sums |

`./compare.sh print` and `./compare.sh tokens` report whether the two
implementations agree on the whole corpus. To compare them on broken input,
`tools/mutate_corpus.py` writes mutated copies of the corpus and a list of
them to pass to both executables.

The two compilers differ in three ways that the comparison leaves out:

| Difference | In the comparison |
|---|---|
| stage0 words a diagnostic in its catalog, and stage1 in the pass that reports it | Both programs print a diagnostic's code and spans, and not its message |
| stage1's parser returns no tree for a file with a syntax error | Both programs print a tree only for a file with no diagnostic |
| stage0's tree holds the methods and law proofs of a trait or an `impl` apart from its other members | stage1's program prints them after the other members, as stage0's printer does |

## Updating state

Truss has no persistent data structures: `copy()` of a `List`, a `Map`, or a
record that holds them takes time in proportion to their size. Code ported
from OCaml often updates a value by copying it, so a loop that updates a
value through such a helper takes quadratic time. Update in place instead:

| Instead of | Write |
|---|---|
| `fn f(x: T, ...) -> T` that copies `x` to change it, called as `x = f(x, ...)` | `fn f(x: mut T, ...)`, or `fn f(x: own T, ...) -> T` that returns `own x with (...)` |
| A map value copied out, changed, and inserted again | `mut map.get_or_insert(key, default: ...).push(...)` |
| `var item = items[i].copy()`, changed, then `items[i] = own item` | `mut items[i].push(...)` |
| A list rebuilt to drop elements | `mut items.retain(...)` |
| A list rebuilt to insert one element | `mut items.insert_at(i, item: ...)` |
| `let saved = s.f.copy()`, then `s.f = []` | `let saved = own s.f`, then `s.f = []` |
| A visited list copied into each recursive call | A `mut` list, pushed before the call and popped after it |
| A lookup that returns a copy of a table's entry | `-> view T`, or `-> Option[view T]` |
| A record that copies a table's entries to serialize them | A record of `view` fields that derives `serialization.Serialize`, beside the record of owned fields that is deserialized |
| A decoded record copied into a table | An `own` parameter, whose fields move into the table |

Copy where the old value must survive, as when a scope splits into two
branches; the `.copy()` then shows the cost where it is paid.

## Benchmark

`python3 -I stage1/tools/benchmark.py remote liquid` copies this
checkout to a directory on `liquid` that it deletes afterwards, builds and
measures there under `flock ~/benchmark/truss.lock`, and reports here. The
measuring takes about a minute:

| Measurement | What a change in it says |
|---|---|
| The corpus, five rounds of both programs, each file at its best of three, split into files under 2 KB and the rest | Throughput, and the overhead of each call to `lex` and `parse` |
| The worst-case inputs of `stage0/tools/benchmark`, at 20,000 repetitions, and 200,000 for the three about numbers | The error paths, and whether one of them became quadratic |
| The deepest chain of `else if` stage1 parses before its stack overflows | The size of stage1's stack frames |
| The syntax trees and diagnostics of the corpus, compared | Whether stage1 still agrees with stage0 |

Each run is saved under `~/.cache/truss-frontend-benchmark/LABEL/`, and the
report compares it with the label's previous run, or with the result that
`--baseline` names. stage0 is timed in the same run as a control: unless a
change edits stage0's lexer or parser, its change says how much the machine
moved, and the ratio of the two cancels that drift. `local` measures this
machine instead, whose load varies too much for a small change to show.

## Unused definitions

stage0 reports a private or internal function or constant that no
definition uses, as `usage.unused_function` or `usage.unused_constant`. It
counts every public one as used, because a package outside the project may
use it, and it reports no unused type. Only `toolchain/` and `compare/` use
stage1's packages, so `tools/find_unused_definitions.py` treats those two
projects as the whole program and reports each definition of `toolchain/`
that the program cannot reach:

```sh
python3 -I stage1/tools/find_unused_definitions.py
```

The script runs `truss check --skip-proofs` on both projects and reads the
references that the check recorded in their databases: each resolved name,
and each callee, function value, and constant in a checked body, including
its contract and invariants. The prover records no reference, so the script
skips it, and a proof that fails does not stop the report. From the
references it decides which definitions are live:

| Definition | Live when |
|---|---|
| Each project's `main`, a test, a theorem, or a law proof | Always, since the toolchain runs or proves it |
| A method or constant written in a trait or an impl | Its trait or impl is live |
| An impl | Its implementing type is live or is defined outside the two projects, since a trait method call records no reference to the impl it dispatches to |
| Any other definition | A live definition references it |

The report lists each definition that is not live, with its visibility and
kind. An impl that a `derives` clause writes shares its type's position, so
the report lists the type alone.

The script checks with the main checkout's compiler, as "Checking stage1 in
a worktree" in [AGENTS.md](../AGENTS.md) describes; seed a worktree's
database first. `--truss` names another compiler. The script decodes the
database with the `kind.ml` and `declarations.ml` in that compiler's dune
build directory. The first check of `compare/` takes about a minute.
