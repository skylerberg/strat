# Known defects

Each test here is an integration test of a defect that the compiler still
has. It states the behavior that the compiler should have, so it fails today.
The runner skips this directory when it discovers the suite, so CI does not
run these tests.

A test here has the format of every other integration test, and its path here
is its path in the suite. Once a fix makes a test pass, move it to the same
path under `integration-tests/`.

Run one test, or a directory of them, with `known-defects` as the root:

```sh
strat run --skip-proofs -C integration-tests/runner -- \
  --root integration-tests/known-defects \
  integration-tests/known-defects/prover/<test>.strat
```

A defect that crashes or hangs the compiler stops the runner, so run such a
test by itself.
