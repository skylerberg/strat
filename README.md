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
`~/.strat/share/strat/standard`. Releases are built for Linux on x86-64,
with glibc 2.34 or later, and macOS on ARM64. Put `~/.strat/bin` on `PATH`.

| Option | Default |
|---|---|
| `--version TAG` | The latest release |
| `--prefix DIRECTORY` | `STRAT_HOME`, else `~/.strat` |

Pass an option to the piped script after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh -s -- --version v0.0.11
```

Run the script again to upgrade. `strat install` installs a program into the
same `bin` directory, which `STRAT_HOME` also moves.

The compiler generates and links machine code itself. It compiles the C of
foreign functions with a C compiler, `clang` or `cc` on `PATH` or the one that
`STRAT_CC` names. Native programs that use C bindings and the native test
runner need a C compiler.
A program that only computes does not. The compiler proves programs with Z3
5.3.3, `z3` on `PATH` or the one that `STRAT_Z3` names.

## Running WebAssembly

`strat run --target wasm32-wasi` and `strat test --target wasm32-wasi` use
Node.js with WASI Preview 1. A WASI build needs no C compiler. Set
`STRAT_WASM_RUNNER` to an executable to run programs with another host.
The test runner uses Node.js for test discovery, output capture and time limits.

```sh
strat test --target wasm32-wasi -o tests.wasm
strat test --target wasm32-wasi --run-binary tests.wasm
```

The Node.js host passes the environment and preopens the working directory
as `.` and the filesystem root as `/`. Run only trusted code. A different host
can supply a narrower set of preopened directories.

WASI Preview 1 omits Unix mode bits. For WASI filesystem metadata,
`permissions.is_synthetic()` returns true. The virtual mode is `0755` for
directories and `0644` otherwise. These modes convey no host access rights.
`files.copy` skips synthetic modes and `files.set_permissions` returns
`SystemError.Unsupported`.

### Browser libraries

`strat build --target wasm32-browser` builds a synchronous browser library
for a package that lists exported root functions under `[browser] exports` in
`strat.toml`. The build writes `<name>.wasm`, `<name>.mjs`, and `<name>.d.mts`
and needs no C compiler. Load the generated ES module with
`await instantiate(await fetch("./<name>.wasm"))` in a page or a Web Worker.
Each instance owns its linear memory and state; an escaping panic or trap
throws a JavaScript `Error` with the Strat backtrace and permanently marks
that instance failed. Browser builds support `standard.console`,
`standard.random`, `standard.time.now`, `standard.time.monotonic`, and
`standard.environment` (`platform`, `local_zone`).

## Building the compiler

The released compiler builds the compiler of a checkout. Run this from the
checkout's root:

```sh
strat build --skip-proofs -C strat/driver
```

A compiler at `PREFIX/bin` uses the standard library at
`PREFIX/share/strat/standard`, so the released compiler builds with the
standard library that it was released with. To build a compiler that uses the
checkout's standard library, link the library into a prefix of its own:

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain --name strat strat/driver
```

`--skip-proofs` skips the proofs, which `strat check -C strat/driver` runs.
CI builds the compiler the same way, from the latest release.

## Cutting a release

Push a `v*` tag on a commit of `main`:

```sh
git tag v0.0.98 origin/main
git push origin v0.0.98
```

The Release workflow builds the `linux-x86_64` and `macos-arm64` archives on
Linux and publishes the release. It builds both compilers with the latest
release, and it compiles C for macOS with the headers of `tools/macos-sysroot`.
Both archives hold the same prebuilt standard library. A job on macOS then runs
the smoketest with the macOS compiler. Publication does not wait for this job,
because GitHub cannot always supply a macOS runner.

If the code that the latest release generates is wrong, build with an earlier
one:

```sh
gh workflow run release.yml -f tag=v0.0.98 -f bootstrap=v0.0.96
```

`-f publish=false` builds the archives without publishing them.

`tools/release/check_glibc.sh` rejects a Linux compiler that requires a glibc
newer than 2.34. CI runs it on each pull request, and `package.sh` runs it on
each Linux release.

Before publication, the workflow runs all of CI on `main` with the Linux archive
and verify its checksum. In this run the new release builds the compiler, and
that compiler proves the standard library and the compiler and runs the tests.
A release that generates wrong code for the compiler is therefore not
published. The run also saves the code databases that CI starts from. A push to
`main` does not cancel it.

## The site

`site/build.sh` builds the site of [strat-lang.org](https://strat-lang.org)
into `site/_build` with pandoc 3.14, which `PANDOC` names when it is not on
`PATH`. The script renders `site/index.md` as the home page, GUIDE.md as
`guide.html`, and `site/not_found.md` as `404.html`, the response to a missing
path. The pages link by absolute path, so preview them from a server:

```sh
python3 -m http.server -d site/_build
```

`site/logo.svg` is the logo, traced from its design, above a tagline set in
Instrument Serif and converted to outlines. `site/giraffe.svg` is the logo's
giraffe alone, and `site/wordmark.svg` is its lettering alone.
`site/fonts/jost.woff2` is the Jost typeface, cut to the Latin characters, and
`site/fonts/OFL.txt` is its license, the SIL Open Font License.
`site/comparison.json` holds the scores and the text of the language comparison
on the home page. `site/languages` holds the logos of the languages. The Java
logo is from Devicon, under the MIT license in
`site/languages/DEVICON_LICENSE.txt`, and the others are from Simple Icons, in
the public domain.

The Site workflow builds the site for each pull request that changes `site/`,
GUIDE.md, or the workflow. A push of such a change to `main` uploads the site
to the S3 bucket that the repository variable `S3_BUCKET` names and
invalidates the CloudFront distribution that `CLOUDFRONT_DISTRIBUTION_ID`
names. The distribution's `strat-lang-redirect` function redirects
strat-lang.com and the `www` hosts to strat-lang.org.

CI runs for a change to `site/*.md`, because it checks the pages' Strat
blocks. It skips a change that edits only the other files of `site/`.

## Layout

| Path | Contents |
|---|---|
| `strat/` | The compiler, one package per directory |
| `standard/` | The standard library |
| `integration-tests/` | Whole-program compiler integration tests and their runner (`integration-tests/runner/`) |
| `integration-tests/incremental/` | Tests that a check after an edit reports what a check from an empty database reports |
| `smoketest/` | A program that CI tests and runs with each compiler that it builds |
| `tools/kv/` | The fuzzer and benchmark of the stores in `strat/kv_stores` |
| `tools/strat-diff/` | Lists the public types, signatures and capabilities that differ between two revisions |
| `tools/strat-doc/` | Generates documentation for a project |
| `tools/strat-doctest/` | Writes each Strat block of Markdown documents as a package for `strat test` |
| `tools/strat-format/` | Formats Strat source |
| `tools/strat-lint/` | Reports lint findings and fixes them |
| `tools/strat-recheck/` | Checks each definition by itself against the code database and compares the result with the full check |
| `tools/strat-show/` | Prints the signatures of a package, module, type, or definition |
| `tools/make-toolchain-prefix.sh` | Links the checkout's standard library into a prefix for a compiler or a tool built from the checkout |
| `tools/macos-sysroot/` | The headers and the stub of `libSystem` that build programs for macOS on another system |
| `tools/release/` | Shared archive packaging and GitHub release publishing scripts |
| `tools/unicode/` | Writes the Unicode tables of the standard library and the lexer |
| `site/` | The pages of strat-lang.org and the script that builds them |
| `install.sh` | Installs a release |
| [GUIDE.md](GUIDE.md) | A guide to writing Strat |
