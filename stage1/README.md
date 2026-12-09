# Stage 1

This directory holds stage1, the Truss toolchain written in Truss, and the
program that times its front end.

| Path | Contents |
|---|---|
| `toolchain/` | A Truss project: the toolchain, one package per directory |
| `smoketest/` | A program that CI tests and runs with each compiler that it builds |
| `frontend_timer/` | The program that times the lexer and the parser |
| `tools/benchmark.py` | The standard benchmark of the lexer and the parser |
| `REGRESSIONS.md` | The claims of the retired OCaml compiler's tests that stage1 does not meet |
| `GHOST_STATE.md` | The design of ghost state in MIR |

The Truss package `frontend_timer` is a project of its own. Its `[paths]`
gives the directories of the packages in `toolchain/` that it reaches:

| Package | Contents | Dependencies |
|---|---|---|
| `support` | Source text and spans in `support.source`, diagnostics and their codes in `support.diagnostic`, and the toolchain's other shared modules | None |
| `token` | Tokens, and the tables of names, numbers, and string literals that they index | `support` |
| `syntax` | The syntax tree, and `syntax.printer`, which prints it for tests and for the pipeline's fingerprints of definitions | `support`, `token` |
| `lexer` | The lexer, with its insertion of line breaks and closing brackets | `support`, `token` |
| `parser` | The parser, with its precedence and context checks | `support`, `syntax`, `token` |

`truss build` in `frontend_timer/` writes the program to
`frontend_timer/frontend_timer`.

The lexer and the parser are independent: `lexer.lex` returns a
`token.Lexed`, and `parser.parse` takes one.

The program takes one command:

| Command | Output |
|---|---|
| `time ROUNDS FILE...` | For each file, the best time in nanoseconds of lexing it and of parsing its tokens over `ROUNDS` runs, then the sums |

## Updating state

Truss has no persistent data structures: `copy()` of a `List`, a `Map`, or a
record that holds them takes time in proportion to their size. A loop that
updates a value by copying it through a helper therefore takes quadratic
time. Update in place instead:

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
checkout to a directory on `liquid` that it deletes afterwards, builds
`frontend_timer` and measures it there under `flock ~/benchmark/truss.lock`,
and reports here. The host builds with the `truss` in `$TRUSS_HOME/bin`, else
in `~/.truss/bin`, else on its `PATH`; `--truss` names another. The
measuring takes about a minute:

| Measurement | What a change in it says |
|---|---|
| The corpus, five rounds, each file at its best of three, split into files under 2 KB and the rest | Throughput, and the overhead of each call to `lex` and `parse` |
| The worst-case inputs in `benchmark.py`, at 20,000 repetitions, and 200,000 for the three about numbers | The error paths, and whether one of them became quadratic |
| The deepest chain of `else if` the parser parses before its stack overflows | The size of the parser's stack frames |

Each run is saved under `~/.cache/truss-frontend-timer/LABEL/`, and the
report compares it with the label's previous run, or with the result that
`--baseline` names. The report gives the spread of the corpus's rounds; a
change smaller than the spread may be the machine's drift. `local` measures
this machine instead, whose load varies too much for a small change to show.
