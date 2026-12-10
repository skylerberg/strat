# Strat

Strat is a statically verified programming language. This repository holds
its compiler, which is written in Strat, its standard library, and tools
written in Strat.

## Installing the compiler

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release from GitHub, checks the archive
against the release's `SHA256SUMS`, and installs the compiler as
`~/.strat/bin/strat` and its standard library under
`~/.strat/share/strat/standard`. Releases are built for Linux on x86-64 and
macOS on ARM64. Put `~/.strat/bin` on `PATH`.

| Option | Variable | Default |
|---|---|---|
| `--version TAG` | `STRAT_VERSION` | The latest release |
| `--prefix DIRECTORY` | `STRAT_HOME` | `~/.strat` |

Pass an option to the piped script after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh -s -- --version v0.0.11
```

Run the script again to upgrade. `strat install` installs a program into the
same `bin` directory, which `STRAT_HOME` also moves.

The compiler builds programs with a C compiler, `clang` or `cc` on `PATH` or
the one that `STRAT_CC` names, and proves them with Z3 5.3.3, `z3` on `PATH`
or the one that `STRAT_Z3` names.

On Linux, install `lld`, the LLVM linker of your `clang`. With `lld`, a
release build keeps ThinLTO's native objects in the object cache, and a later
release link generates code again only for the modules that changed. Without
it, `clang` links with GNU `ld`, and every release link generates code for the
whole program.

## Building the compiler

The released compiler builds the compiler of a checkout. Run this from the
checkout's root:

```sh
STRAT_STANDARD="$HOME/.strat/share/strat/standard" \
  strat build --skip-proofs -C strat/driver
```

The compiler is written to `strat/driver/driver`. `STRAT_STANDARD`
gives the released compiler the standard library that it was released with.
Without it, `strat` finds the checkout's `standard/`, which may use a feature
that the release lacks. `--skip-proofs` skips the proofs, which
`strat check -C strat/driver` runs. CI builds the compiler the
same way, from the latest release.

## Layout

| Path | Contents |
|---|---|
| `strat/` | The compiler, one package per directory |
| `standard/` | The standard library |
| `smoketest/` | A program that CI tests and runs with each compiler that it builds |
| `tools/strat-diff/` | Lists the public types and signatures that differ between two revisions |
| `tools/strat-doc/` | Generates documentation for a project |
| `tools/strat-doctest/` | Writes each Strat block of Markdown documents as a package for `strat test` |
| `tools/strat-format/` | Formats Strat source |
| `tools/strat-lint/` | Reports lint findings and fixes them |
| `tools/strat-proofs/` | Inspects the work of the prover |
| `tools/unicode/` | Writes the Unicode tables of the standard library and the lexer |
| `install.sh` | Installs a release |
| [GUIDE.md](GUIDE.md) | A guide to writing Strat |
