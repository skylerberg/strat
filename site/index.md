::: hero
# Strat

Strat is a statically verified programming language.

When `strat check` accepts a program, no integer overflows, no index is out of
bounds, no value is used after free, no two concurrent branches race on the
same value, and every function satisfies its contract and terminates.

[Read the guide](/guide.html){.button} [Install](#install){.button .secondary}
:::

::: example
## A first program

```strat
use standard.console

fn largest(values: List[Int64]) -> Int64
  requires !values.is_empty()
  ensures forall index in 0..values.length() => values[index] <= result
{
  var best = values[0]
  for index in 0..values.length()
    invariant forall earlier in 0..index => values[earlier] <= best
  {
    if values[index] > best {
      best = values[index]
    }
  }
  best
}

fn report(scores: List[Int64])
  uses Console
{
  if scores.is_empty() {
    Console.print_line("No scores yet")
  } else {
    Console.print_line("Best score: ${largest(scores)}")
  }
}

test "the report names the largest score" {
  var screen = console.CapturedConsole.new()
  provide mut screen {
    report([3, 9, 4])
  }
  assert screen.captured_output() == "Best score: 9\n"
}
```

- Every caller of `largest` proves its precondition, the `requires` clause.
  `report` calls it only in the branch where the list is nonempty.
- The body proves the postcondition, the `ensures` clause, from the loop
  invariant.
- Indexing is a proof obligation. Without the precondition, `strat check`
  rejects `values[0]` with `error[prover.out_of_bounds]`.
- `uses Console` declares the only effect of `report`. The test provides a
  captured console, so it runs without real I/O and its result is cached until
  the code it reaches changes.
:::

::: rules
## Four rules define the language

::: rule
### Signature-isolated verification

Each definition is checked alone against the signatures it calls: types,
capabilities, contracts, and costs. Callers rely only on signatures, never
bodies.
:::

::: rule
### No mutable aliasing

Values have a single owner and are freed when their owner goes out of scope,
with no garbage collector and no lifetime annotations. Functions mutate only
`mut` parameters.
:::

::: rule
### Effects are capabilities

Functions declare effects with `uses`, and a function with no `uses` clause is
pure. Tests substitute in-memory fakes with `provide`, which makes test runs
deterministic and cacheable.
:::

::: rule
### Fallible operations are proof obligations

Arithmetic overflow, division by zero, out-of-bounds indexing, and invalid
shifts must be ruled out by contracts or control flow, or handled explicitly.
Crashing requires `uses Panic`.
:::
:::

::: install
## Install

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release, checks the archive against the
release's `SHA256SUMS`, and installs the compiler as `~/.strat/bin/strat`.
Releases are built for Linux on x86-64 and macOS on ARM64.

The compiler builds programs with a C compiler, `clang` or `cc`, and proves
them with Z3 5.3.3. [The guide](/guide.html) starts from `strat new`.
:::
