# Truss

Truss is a statically verified programming language. This repository holds
its compiler, which is written in Truss, its standard library, and tools
written in Truss.

## Installing the compiler

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/truss/main/install.sh | sh
```

`install.sh` downloads the latest release from GitHub, checks the archive
against the release's `SHA256SUMS`, and installs the compiler as
`~/.truss/bin/truss` and its standard library under
`~/.truss/share/truss/standard`. Releases are built for Linux on x86-64 and
macOS on ARM64. Put `~/.truss/bin` on `PATH`.

| Option | Variable | Default |
|---|---|---|
| `--version TAG` | `TRUSS_VERSION` | The latest release |
| `--prefix DIRECTORY` | `TRUSS_HOME` | `~/.truss` |

Pass an option to the piped script after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/truss/main/install.sh | sh -s -- --version v0.0.5
```

Run the script again to upgrade. `truss install` installs a program into the
same `bin` directory, which `TRUSS_HOME` also moves.

The compiler builds programs with a C compiler, `clang` or `cc` on `PATH` or
the one that `TRUSS_CC` names, and proves them with Z3 5.3.3, `z3` on `PATH`
or the one that `TRUSS_Z3` names.

## Building the compiler

The released compiler builds the compiler of a checkout. Run this from the
checkout's root:

```sh
TRUSS_STANDARD="$HOME/.truss/share/truss/standard" \
  truss build --skip-proofs -C stage1/toolchain/driver
```

The compiler is written to `stage1/toolchain/driver/driver`. `TRUSS_STANDARD`
gives the released compiler the standard library that it was released with.
Without it, `truss` finds the checkout's `standard/`, which may use a feature
that the release lacks. `--skip-proofs` skips the proofs, which
`truss check -C stage1/toolchain/driver` runs. CI builds the compiler the
same way, from the latest release.

## Layout

| Path | Contents |
|---|---|
| `stage1/toolchain/` | The compiler, one package per directory |
| `standard/` | The standard library |
| `tools/truss-diff/` | Lists the public types and signatures that differ between two revisions |
| `tools/truss-doc/` | Generates documentation for a project |
| `tools/truss-format/` | Formats Truss source |
| `tools/truss-lint/` | Reports lint findings and fixes them |
| `tools/truss-proofs/` | Inspects the work of the prover |
| `tools/unicode/` | Writes the Unicode tables of the standard library and the lexer |
| `install.sh` | Installs a release |
| [GUIDE.md](GUIDE.md) | A guide to writing Truss |
| [SPECIFICATION.md](SPECIFICATION.md) | The language's specification |
| [DESIGN.md](DESIGN.md) | The reasons for the language's design |
