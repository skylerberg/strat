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
| `tools/` | Generators of `lexer`'s table of forbidden characters and of mutated copies of the corpus |

The Truss package `compare` is a project of its own. Its `[paths]` gives the
directories of the front end's packages in `toolchain/`:

| Package | Contents | Dependencies |
|---|---|---|
| `source` | Source text, spans, and diagnostics | None |
| `token` | Tokens, and the tables of names, numbers, and string literals that they index | `source` |
| `syntax` | The syntax tree | `source`, `token` |
| `lexer` | The lexer, with its insertion of line breaks and closing brackets | `source`, `token` |
| `parser` | The parser, with its precedence and context checks | `source`, `syntax`, `token` |

`compare.syntax_print` prints the syntax tree in the format of
`stage0/test/syntax_print`. `truss build` in `compare/` writes the program to
`compare/compare`.

The lexer and the parser are independent: `lexer.lex` returns a
`token.Lexed`, and `parser.parse` takes one.

Both executables take the same commands:

| Command | Output |
|---|---|
| `print FILE...` | The syntax tree of each file, then its diagnostics with their notes |
| `tokens FILE...` | The tokens of each file, with their spans, then the lexer's diagnostics |
| `time ROUNDS FILE...` | For each file, the best time in nanoseconds of lexing it and of parsing its tokens over `ROUNDS` runs, then the sums |

`./compare.sh print` and `./compare.sh tokens` report whether the two
implementations agree on the whole corpus. To compare them on broken input,
`tools/mutate_corpus.py` writes mutated copies of the corpus and a list of
them to pass to both executables.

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
