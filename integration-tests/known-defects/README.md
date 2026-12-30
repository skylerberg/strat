# Known defects

Each test here is an integration test of a defect that the compiler still
has. It states the behavior that the compiler should have, so it fails today.
The runner skips this directory when it discovers the suite, so CI does not
run these tests.

A test here has the format of every other integration test, and its path here
is its path in the suite. Once a fix makes a test pass, move it to the same
path under `integration-tests/`.

Install the runner beside the checkout's standard library. Then run one test,
or a directory of them, with `known-defects` as the root:

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain integration-tests/runner
_build/toolchain/bin/integration-tests \
  --root integration-tests/known-defects \
  integration-tests/known-defects/prover/<test>.strat
```

An edit sequence under `edits/` runs the compiler that `STRAT_COMPILER` names,
or the `strat` on `PATH`. Set it to `_build/toolchain/bin/strat` to test the
checkout.

The tests under `wasm/` run in `node`, which must have WebAssembly JSPI, as
Node.js 26 does.

A defect that crashes or hangs the compiler stops the runner, so run such a
test by itself.
