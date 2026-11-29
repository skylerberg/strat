# The Truss Programming Language

## Introduction

Truss is a programming language in which the compiler proves that a program
satisfies its signatures. When `truss check` accepts a program, no integer
overflows, no index is out of bounds, no value is used after it is freed, no
two parallel branches race on the same value, and every function satisfies
its contract and terminates. Every effect a function can perform, such as
reading a file, printing, or running forever, is an explicit *capability* in
its signature.

This guide teaches Truss from scratch. It assumes prior programming
experience in another language, but not familiarity with Truss or formal
verification. Chapters build on one another; the appendices serve as a
reference.

### What makes Truss different

Four design rules shape every program:

- **Every definition is checked in isolation against the signatures it calls.**
  A signature states types, capabilities, contracts, and costs. The compiler
  proves each body satisfies its signature, and callers rely only on
  signatures.
- **No two names alias a mutable value.** A function mutates only parameters
  declared `mut`. Values are freed when their owner goes out of scope, with
  no garbage collector and no lifetime annotations.
- **Effects are capabilities.** A function that prints declares
  `uses Console`; a function with no `uses` clause is pure. Tests provide
  in-memory fakes for the console, file system, and clock, keeping test runs
  deterministic.
- **Every fallible operation is a proof obligation.** When the compiler
  cannot prove an integer operation or index safe, the code does not compile
  until you establish the bound or handle failure explicitly. Crashing is
  allowed only in functions that declare `uses Panic`.

Truss has no comments. Comments drift out of date silently, so intent lives
in forms the compiler checks: names, contracts, invariants, and tests.

### How to use this guide

| Chapters | Part |
|---|---|
| 1 to 3 | Toolchain setup, a first program, and core syntax |
| 4 to 11 | Ownership, types, modules, collections, errors, traits, functions as values, and capabilities |
| 12 to 15 | Testing, contracts and proofs, parallelism and concurrency, and advanced features |

Every `truss` code block in this guide compiles as a standalone file (or as
part of a multi-file package shown in the chapter). Plain text blocks show
commands, output, or rejected code with its compiler diagnostic.

### Contents

1. [Getting Started](#1-getting-started)
2. [Programming a Guessing Game](#2-programming-a-guessing-game)
3. [Common Programming Concepts](#3-common-programming-concepts)
4. [Ownership](#4-ownership)
5. [Records and Sum Types](#5-records-and-sum-types)
6. [Packages and Modules](#6-packages-and-modules)
7. [Collections](#7-collections)
8. [Error Handling](#8-error-handling)
9. [Generics, Traits, and Laws](#9-generics-traits-and-laws)
10. [Lambdas and Function Types](#10-lambdas-and-function-types)
11. [Capabilities](#11-capabilities)
12. [Writing Tests](#12-writing-tests)
13. [Contracts and Proofs](#13-contracts-and-proofs)
14. [Parallelism and Concurrency](#14-parallelism-and-concurrency)
15. [Advanced Features](#15-advanced-features)

Appendices: [A. Keywords](#appendix-a-keywords),
[B. Operators](#appendix-b-operators),
[C. The truss Command](#appendix-c-the-truss-command),
[D. The Standard Library](#appendix-d-the-standard-library).

## 1. Getting Started

### Installation

The `truss` command is the whole toolchain: it checks, tests, builds, and
runs Truss code. It needs two other programs on your `PATH`:

| Program | Used for | Override |
|---|---|---|
| A C compiler, `clang` or `cc` | Building programs | `TRUSS_CC` |
| Z3 5.3.3, as `z3` | Proving programs correct | `TRUSS_Z3` |

Truss builds programs for Linux and macOS, on x86-64 and ARM64. Check that
the toolchain runs:

```text
$ truss --version
stage0 (Truss 0.1, Unicode 18.0.0)
```

### Hello, world

`truss new` creates a package, the unit of Truss code that has a name and a
manifest:

```text
$ truss new hello
Created the package hello in hello.
$ cd hello
```

The directory holds two files. `truss.toml` is the package's manifest:

```toml
[package]
name = "hello"
truss = "0.1"
```

`truss = "0.1"` names the version of the language the package is written
in. `main.truss` holds the program. Replace its contents with:

```truss
fn main(arguments: List[String]) -> ExitCode
  uses Console
{
  Console.print_line("Hello, world!")
  ExitCode.success
}
```

Then run it:

```text
$ truss run
Hello, world!
```

Four things in this program recur in every Truss program:

- **`fn main`** is the program's entry point. It receives the command-line
  arguments as a `List[String]` (starting with the program name) and returns
  an `ExitCode` for the process exit status.
- **`uses Console`** declares that `main` uses the console. Without this
  clause, `truss check` rejects `Console.print_line`.
- **`Console.print_line("Hello, world!")`** calls `print_line` on the
  `Console` capability.
- **`ExitCode.success`** is the final expression of the body, so it is the
  return value. Truss has no semicolons; line breaks terminate statements.

### The truss command

| Command | Effect |
|---|---|
| `truss check` | Report every error: syntax, types, ownership, capabilities, and proofs |
| `truss run` | Build the program for development and run it |
| `truss test` | Run the package's tests |
| `truss build` | Build a release binary named after the package |

```text
$ truss check
$ truss build
Built hello.
$ ./hello
Hello, world!
```

`truss check` prints nothing when the code has no errors or warnings.
Warnings, such as an unused private function, do not stop a build, while any
error, including a failed proof, stops `truss run`, `truss test`, and
`truss build`. [Appendix C](#appendix-c-the-truss-command) lists all commands
and flags.

### Reading a diagnostic

Leave out the `uses Console` line and check the program again:

```text
$ truss check
main.truss:3:3: error[capabilities.not_available]: This call uses `Console`, which is not available here. Declare it with `uses Console`, or `provide` an implementation.
  |   Console.print_line("Hello, world!")
  |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

1 error
```

A diagnostic gives the file, line, and column; a code, such as
`capabilities.not_available`, that names the kind of error; and a message
that says how to fix it. Many diagnostics also carry a `fix:`, an edit that
makes the code compile. Read the error before accepting a fix so you address
the cause rather than a symptom: for an ownership error, the mechanical fix
may insert `.copy()` when changing a parameter mode or moving with `own` is
better. For routine edits such as a misspelled label or missing parentheses,
`truss check --fix` applies every fix that is its diagnostic's only fix and
leaves diagnostics with multiple choices for you to decide.

## 2. Programming a Guessing Game

This chapter builds a small program to show how a Truss program comes
together. The program picks a random number from 1 to 100, asks you to guess
it, and says whether each guess is too small, too big, or right. Later
chapters explain each feature it uses.

```text
$ truss new guessing_game
Created the package guessing_game in guessing_game.
$ cd guessing_game
```

### Reading a guess and picking a secret

The first version generates a random number from 1 to 100 and reads a line
from standard input:

```truss
use standard.random

fn main(arguments: List[String]) -> ExitCode
  uses Console, Random
{
  Console.print_line("Guess the number!")
  let secret = random.below(100) + 1
  Console.print_line("The secret number is: ${secret}")
  Console.print_line("Please input your guess.")
  let Some(guess) = Console.read_line() else {
    return ExitCode.failure
  }
  Console.print_line("You guessed: ${guess}")
  ExitCode.success
}
```

- **`use standard.random`** imports the `random` module. Truss imports
  modules rather than individual names, so calls stay qualified as
  `random.below(100)`.
- **`uses Console, Random`** declares both effects. Because `random.below`
  uses `Random`, omitting `Random` from `main` is a capability error.
- **`Console.read_line()`** returns `Option[String]`: `Some(line)` when a
  line is available, or `None` at end of input. `let Some(guess) = ... else`
  unwraps the value and runs the `else` block (which must diverge, here via
  `return`) when the result is `None`.
- **`"${guess}"`** interpolates `guess` into the string. Trying to
  interpolate `Option[String]` directly fails because `Option` does not
  implement `Display`.

`truss show` inspects any definition's signature:

```text
$ truss show standard.random.below
standard/random/random.truss:283
public fn below(bound: UInt64) -> UInt64
  uses Random, Panic unless bound > 0
  ensures result < bound
```

`Panic unless bound > 0` requires a caller without `Panic` to prove
`bound > 0`, and `ensures result < bound` is a postcondition callers rely on.
That postcondition lets the compiler prove `random.below(100) + 1` fits in a
`UInt64` without overflowing ([Chapter 3](#integer-overflow)).

### Parsing, comparing, and looping until right

`Console.read_line()` returns a `String`, so comparing it with `secret`
requires parsing it as a `UInt64` first. Wrapping the prompt in `while true`
repeats until the player wins. With only `uses Console, Random`, the compiler
rejects the loop:

```text
main.truss:8:3: error[capabilities.not_available]: This loop has no measure, so it uses `RunForever`, which is not available here. Declare it with `uses RunForever`, or give the loop a `decreases` clause.
  |   while true {
  |   ^^^^^^^^^^^^

1 error
```

Nothing guarantees that the player ever guesses right, so the loop may
diverge. **Every Truss function terminates unless it declares `RunForever`**,
which is a capability like `Console`. Loops the compiler proves terminate,
such as `for` loops over ranges, need no `uses` clause
([Chapter 13](#termination)).

```truss
use standard.random

fn main(arguments: List[String]) -> ExitCode
  uses Console, Random, RunForever
{
  Console.print_line("Guess the number!")
  let secret = random.below(100) + 1
  while true {
    Console.print_line("Please input your guess.")
    let Some(line) = Console.read_line() else {
      return ExitCode.failure
    }
    let Ok(guess) = UInt64.parse(line.trim()) else {
      Console.print_line("Please type a number!")
      continue
    }
    Console.print_line("You guessed: ${guess}")
    match guess.compare(secret) {
      Less => Console.print_line("Too small!")
      Greater => Console.print_line("Too big!")
      Equal => {
        Console.print_line("You win!")
        break
      }
    }
  }
  ExitCode.success
}
```

- **`UInt64.parse(line.trim())`** trims whitespace and returns
  `Result[UInt64, ParseIntegerError]`: `Ok` on success, or `Err` describing
  the parse failure. `let Ok(guess) = ... else` skips invalid input with
  `continue`.
- **`guess.compare(secret)`** returns an `Ordering` (`Less`, `Equal`, or
  `Greater`). `match` must be exhaustive: omitting any variant is an error.
  An arm's body is a single expression or statement, or a braced block as in
  `Equal`.

### Testing the verdict

Computing the verdict needs no capabilities, so extracting it into a pure
function makes it directly testable:

```truss
fn verdict(guess: UInt64, secret: UInt64) -> String {
  match guess.compare(secret) {
    Less => "Too small!"
    Greater => "Too big!"
    Equal => "You win!"
  }
}

test "a guess below the secret is too small" {
  assert verdict(10, secret: 50) == "Too small!"
}

test "the secret itself wins" {
  assert verdict(50, secret: 50) == "You win!"
}
```

```text
$ truss test
2 passed in 0.2s (check 0.0s, build 0.1s, tests 0.0s)
```

`verdict` has no `uses` clause, so it is pure and deterministic. Arguments
can be passed by position (`verdict(guess, secret)`) or with a parameter
label (`secret: 50`) when a bare value would be unclear.

In `main`, the `match` simplifies to:

```text
Console.print_line(verdict(guess, secret))
if guess == secret {
  break
}
```

## 3. Common Programming Concepts

This chapter covers what most languages have: variables, types, functions,
and control flow. The examples are written as tests, which run with `truss
test`; [Chapter 12](#12-writing-tests) covers tests fully. For now, `test
"name" { ... }` is a block of code that runs, and `assert condition` fails
the test when the condition is false.

### Variables

`let` binds a name to a value that does not change, and `var` binds one that
can:

```truss
test "variables" {
  let width = 5
  var area = width * 3
  area += 1
  assert area == 16
}
```

Assigning to a `let` is a compile error. A few naming and usage rules hold
everywhere:

- Values, functions, fields, and modules use `lower_snake_case`. Types,
  variants, traits, and capabilities use `UpperCamelCase`.
- **Shadowing is forbidden.** Declaring `let name = name.trim()` when `name`
  is already in scope is an error, so each name refers to a single binding
  throughout its scope.
- **Unused variables produce a warning.** Write `_` to ignore a binding.
- **Unused values are errors.** A statement whose type is not `Unit` cannot
  be silently discarded; write `let _ = expression` to discard a value
  explicitly.

### Constants

A top-level `let` defines a compile-time constant with an explicit type:

```truss
let seconds_per_hour: UInt64 = 60 * 60

fn to_seconds(hours: UInt64) -> UInt64
  requires hours * 60 * 60 <= UInt64.maximum
{
  hours * 60 * 60
}

let seconds_per_day: UInt64 = to_seconds(24)
let greeting: String = "A day has ${seconds_per_day} seconds."

test "constants" {
  assert seconds_per_hour == 3600
  assert seconds_per_day == 86400
  assert greeting.length() == 24
}
```

- **Constants are evaluated at compile time** and stored as static data, so
  lookup tables cost nothing at startup and proofs know their values
  ([Chapter 13](#13-contracts-and-proofs)).
- **Constant expressions are pure data.** They can call pure functions (no
  capabilities, `Panic`, or `RunForever`), cannot contain functions or
  run-time handles, and cannot depend on themselves cyclically.
- **Truss has no mutable globals.** `var` is allowed only inside functions;
  mutable state lives in local variables, `mut` parameters, or capabilities.

### Data types

Every value has a static type. The compiler infers a variable's type from
its declaration when unambiguous; write an annotation when needed, as in
`let small: UInt8 = 3`.

#### Integers

| Type | Range |
|---|---|
| `Int8`, `Int16`, `Int32`, `Int64` | Signed, from -2<sup>n-1</sup> to 2<sup>n-1</sup> - 1 |
| `UInt8`, `UInt16`, `UInt32`, `UInt64` | Unsigned, from 0 to 2<sup>n</sup> - 1 |

```truss
test "integer literals" {
  let million = 1_000_000
  let mask: UInt8 = 0b1010_0101
  let color: UInt32 = 0xFF8800
  let permissions: UInt16 = 0o755
  assert million == 1000000
  assert mask == 165
  assert color == 16746496
  assert permissions == 493
}
```

An integer literal takes its type from context, defaulting to `Int64`. Sizes
and counts, such as `length()`, have type `UInt64`.

**Integer types never convert implicitly.** Combining a `UInt8` with a
`UInt64` is a compile error. Conversions are explicit methods on the target
type: `from_integer` converts values proven to fit (always true when
widening; panics on overflow under `uses Panic`), `try_from_integer` returns
a `Result` for narrowing conversions, and `to_float64` / `to_float32` /
`Int64.try_from_float64` convert between integers and floats:

```truss
test "conversions" {
  let small: UInt8 = 200
  let wide = UInt64.from_integer(small)
  assert wide == 200
  assert UInt8.try_from_integer(wide).is_ok()
  assert UInt8.try_from_integer(wide * 2).is_err()
  assert wide.to_float64() == 200.0
}
```

#### Integer overflow

In most languages, adding two large integers either wraps around silently or
stops the program. In Truss, **the compiler proves that no integer operation
overflows.** This function does not compile:

```text
fn add(left: UInt8, right: UInt8) -> UInt8 {
  left + right
}
```

```text
main.truss:2:3: error[prover.overflow]: `left + right` may overflow `UInt8`. It can also be checked first with an `if`, or done with the checked operation.
  |   left + right
  |   ^^^^^^^^^^^^
  fix: Add `requires left + right <= UInt8.maximum`
    replace " " with "\n  requires left + right <= UInt8.maximum\n" at main.truss:1:43

1 error
```

Nothing in scope bounds `left` or `right`, so the prover cannot rule out an
overflow, and the message lists the ways to fix it. Each makes a different promise:

```truss
fn add_in_range(left: UInt8, right: UInt8) -> UInt8
  requires left + right <= UInt8.maximum
{
  left + right
}

fn add_if_fits(left: UInt8, right: UInt8) -> Option[UInt8] {
  if left <= UInt8.maximum - right { Some(left + right) } else { None }
}

fn add_checked(left: UInt8, right: UInt8) -> Option[UInt8] {
  left.checked_add(right)
}

fn add_clamped(left: UInt8, right: UInt8) -> UInt8 {
  left.saturating_add(right)
}

fn add(left: UInt8, right: UInt8) -> UInt8
  uses Panic unless left + right <= UInt8.maximum
{
  left + right
}

fn increment(value: UInt8) -> UInt8
  uses Panic
{
  add(value, right: 1)
}

test "ways to handle a sum that may not fit" {
  assert add_in_range(100, right: 155) == 255
  assert add_if_fits(200, right: 100) == None
  assert add_checked(200, right: 55) == Some(255)
  assert add_clamped(200, right: 100) == 255
  assert add(100, right: 155) == 255
}

test "a caller that may overflow declares Panic" uses Panic {
  assert increment(41) == 42
}
```

| Function | Promise |
|---|---|
| `add_in_range` | Every caller proves that the sum fits: a `requires` clause is a precondition |
| `add_if_fits` | The `if` establishes the bound before adding, and the `else` branch returns `None` when the sum does not fit |
| `add_checked` | Standard-library checked arithmetic: returns `None` when the sum does not fit |
| `add_clamped` | Standard-library saturating arithmetic: clamps at `UInt8.maximum` instead of overflowing |
| `add` | Stops the program if the sum does not fit, and only when the caller did not prove the condition |

**Prefer `requires` when every caller should prove the bound, or return
`Option` / use `checked_*` or `saturating_*` when overflow is a normal
case.** Use `uses Panic unless` only when a function must serve both callers
that prove the condition and callers, such as scripts or prototypes, that
accept a crash. The compiler proves the body without `Panic` whenever the
condition holds, so a caller that proves it needs no `Panic`. A caller that
cannot, such as `increment`, declares `uses Panic`, and plain `Panic`
propagates to every caller.

Arithmetic in a contract is exact, so `left + right <= UInt8.maximum` states
the condition itself rather than a smaller bound that implies it.

In code that has `Panic`, an addition that does not fit stops the program
with `arithmetic overflow`, so nothing about it is proven. Code without
`Panic` proves every addition, and its release build checks none. To stop
with a message of your own, write
`left.checked_add(right).expect("the sum fits in a UInt8")`.
[Chapter 8](#8-error-handling) covers failure in detail.

Division by zero and a shift by too many bits follow the same rule. An index
out of bounds is proven even in code that has `Panic`.

#### Floating point

`Float64` and `Float32` follow IEEE 754. Floating-point operations never
panic: division by zero produces infinity, and `0.0 / 0.0` produces NaN.
Float literals use a decimal point (`0.5`) or an exponent (`1e-9`) and
default to `Float64`.

```truss
test "floats" {
  let ratio = 0.5
  assert ratio * 2.0 == 1.0
  let tiny: Float32 = 1e-3
  assert tiny < 1.0
}
```

#### Booleans, characters, and strings

`Bool` has two values, `true` and `false`. Conditions must be `Bool`: Truss
never coerces numbers or strings to booleans.

`Character` is a Unicode scalar value. A character literal is a tagged
string, `Character"é"`, verified at compile time to hold a single scalar
value.

`String` is UTF-8 text. String literals use double quotes and support
`${...}` interpolation. Strings have no `+` operator
([Chapter 7](#strings)).

```truss
test "booleans, characters, and strings" {
  let is_ready = true
  assert is_ready && !false
  let letter = Character"é"
  assert letter != Character"e"
  let name = "Ada"
  assert "Hello, ${name}!" == "Hello, Ada!"
}
```

#### Unit and Never

`Unit` has a single value, also written `Unit`; functions without a `->`
return type return `Unit`. `Never` is the uninhabited type: diverging
expressions such as `return` or `break` have type `Never` and unify with
any expected type.

#### Arrays

`Array[Element, count]` stores exactly `count` elements inline rather than
on the heap. An array literal uses `[...]` syntax when an array type is
expected:

```truss
test "arrays" {
  let flags: Array[Bool, 3] = [true, false, true]
  assert flags[2]
}
```

Most collections use growable `List`s ([Chapter 7](#7-collections)). Where
other languages return anonymous tuples, Truss uses records with named
fields ([Chapter 5](#5-records-and-sum-types)).

### Functions

A function is declared with `fn`, its parameters with their types, and its
result type after `->`:

```truss
fn area(width: UInt64, height: UInt64) -> UInt64
  requires width * height <= UInt64.maximum
{
  width * height
}

fn greeting(name: String, punctuation: String = "!") -> String {
  "Hello, ${name}${punctuation}"
}

fn describe(count: UInt64) -> String {
  if count == 0 {
    return "none"
  }
  "${count} items"
}

test "calling functions" {
  assert area(3, 4) == 12
  assert area(height: 4, width: 3) == 12
  assert greeting("Ada") == "Hello, Ada!"
  assert greeting("Ada", punctuation: "?") == "Hello, Ada?"
  assert describe(0) == "none"
  assert describe(3) == "3 items"
}
```

- **A block's value is its last expression.** `area` returns `width *
  height`. `return` leaves a function early. A function without `->` returns
  `Unit`.
- **Arguments are passed by position, and a label names a parameter,** as in
  `area(3, 4)` and `area(height: 4, width: 3)`. Labeled arguments come after
  the positional ones, in any order, and every argument is evaluated in the
  order written.
- **A parameter can have a default,** as `punctuation` does, and a call can
  leave the argument out. A label skips the parameters with defaults before
  it, as in `connect(host, secure: false)` for `fn connect(host: HostName,
  port: UInt16 = 443, secure: Bool = true)`.
- **A record is built by field name, not by position,** as in
  `Interval(start: low, stop: high)`, because its fields have no order. A
  variable named like a field needs no label: `Interval(start, stop)`.
  [Chapter 5](#5-records-and-sum-types) covers records.
- **Clauses between the signature and the body** state what the function
  requires and promises. `requires width * height <= UInt64.maximum` is a
  precondition that every call proves, as the test's calls do.
  [Chapter 13](#13-contracts-and-proofs) covers clauses.

Truss has no overloading by argument types: each name in a scope refers to a
single function. Definition order within a file does not matter.

### Comments

Truss has no comments. Put documentation where the compiler checks it:

| Intent | Truss form |
|---|---|
| Purpose of a definition | Its name |
| Preconditions and postconditions | Signature, `requires`, and `ensures` |
| Property that always holds | Type `invariant` or trait `law` |
| Performance guarantee | `cost` clause |
| Usage example | A `test` named for the behavior it checks |
| Rationale for a branch or rule | A descriptive helper name, such as `treat_missing_account_as_empty` |
| Package overview | A Markdown file beside the code |

### Control flow

#### if

`if` takes a `Bool` condition and is an expression, so it can produce a
value:

```truss
fn parity(number: Int64) -> String {
  if number % 2 == 0 { "even" } else { "odd" }
}

fn sign(number: Int64) -> Int64 {
  if number > 0 {
    1
  } else if number < 0 {
    -1
  } else {
    0
  }
}

test "if is an expression" {
  assert parity(4) == "even"
  assert sign(-5) == -1
}
```

When an `if` is used as a value, both branches have the same type. An `if`
without an `else` has type `Unit`.

#### Loops

`while` repeats while its condition holds, and `for` visits each value of a
range or a collection:

```truss
test "loops" {
  var count = 0
  while count < 3 {
    count += 1
  }
  assert count == 3
  var seen: List[UInt64] = []
  for value in 1..=5 {
    if value == 2 {
      continue
    }
    if value == 5 {
      break
    }
    mut seen.push(value)
  }
  assert seen == [1, 3, 4]
}
```

| Range | Values |
|---|---|
| `0..n` | From 0 up to, but not including, `n` |
| `1..=n` | From 1 up to and including `n` |

`continue` starts the next iteration, and `break` leaves the loop. A loop is
a statement: it has no value. `while true` with no `break` has type `Never`,
since it never ends.

`mut seen.push(value)` calls a method that changes `seen`. The `mut` in
front of the call is required, and the next chapter explains why.

#### match

`match` compares a value against patterns and runs the first arm that
matches:

```truss
fn describe_count(count: UInt64) -> String {
  match count {
    0 => "none"
    1 => "one"
    2..=9 => "a few"
    _ => "many"
  }
}

test "match on a number" {
  assert describe_count(1) == "one"
  assert describe_count(5) == "a few"
  assert describe_count(50) == "many"
}
```

A `match` covers every possible value, and `_` matches anything. [Chapter
5](#pattern-matching) covers patterns fully.

## 4. Ownership

Ownership is how Truss manages memory and keeps code from changing a value
behind your back. It replaces both a garbage collector and the references of
languages such as C++ and Rust. There are no references to store and no
lifetimes to write. Instead, one rule holds everywhere:

**Every variable holds its own value, and no two names alias a value that
either can mutate.**

When a function receives a list, no other part of the program can change
that list while the function runs. When a variable goes out of scope, its
value is freed, because nothing else can refer to it. And code running in
parallel cannot race, because two branches never share a value that one of
them changes.

### Values and copies

Assigning a value to a new variable gives that variable its own value.
Changing one never changes the other:

```truss
test "a copy is independent" {
  var first: List[Int64] = [1, 2]
  var second = first.copy()
  mut second.push(3)
  assert first == [1, 2]
  assert second == [1, 2, 3]
}
```

Some types copy implicitly, and some do not:

- **`Plain` types copy implicitly.** A type made only of fixed-size data with
  nothing on the heap is `Plain`: the integers, the floats, `Bool`,
  `Character`, and the records, sum types, and arrays made only of those.
  `let b = a` copies `a`.
- **Other types copy only with `copy()`.** A `String`, a `List`, a `Map`, or
  a `Set` owns memory on the heap, and copying one allocates, so Truss makes
  every such copy visible. These types are `Copyable`: they have a `copy()`
  method.
- **A handle, such as an open file, is not `Copyable` at all.**

The compiler decides which of these traits a type has from its fields, so
you do not declare them, except on an opaque type ([Chapter
6](#visibility)), which states `derives Copyable` or `derives Plain` because
other packages cannot see its fields.

### Moving

A non-`Plain` value can also be *moved*: its ownership passes to another
variable, a field, a collection, or a function, and the original name can
no longer be used. `own` marks a move:

```truss
fn collect_names(first: own String, second: own String) -> List[String] {
  var names: List[String] = []
  mut names.push(own first)
  mut names.push(own second)
  names
}

test "moved names end up in the list" {
  assert collect_names("Ada", second: "Grace") == ["Ada", "Grace"]
}
```

`push` takes ownership of its argument, so the call writes `own first`. Using
`first` again after the move is an error, and the compiler offers to copy at
the move instead:

```text
main.truss:3:22: error[ownership.use_after_move]: `name` is used after it was moved.
  |   mut names.push(own name)
  |                      ^^^^
  note: main.truss:2:22: `name` is moved here.
  fix: Pass a copy at the move instead.
    delete "own " at main.truss:2:18
    insert ".copy()" at main.truss:2:26

1 error. `truss check --fix` fixes it.
```

Leaving out `own` is also an error because moves and copies are always
explicit. An owned value is required wherever a value is stored: in a `var`,
an `own` parameter, a record field, a collection element, or a return value.
A *place* (a variable, field, or element) in one of those positions needs
`own` or `.copy()`; a *temporary* (a literal or call result) needs neither
because nothing else aliases it.

### Parameter modes

A parameter has one of three modes, and the call site repeats the mode for
every place it passes:

| Parameter | Call | The function may |
|---|---|---|
| `items: List[Int64]` | `has_negative(items)` | Read the caller's value without copying it |
| `items: mut List[Int64]` | `clear(mut items)` | Mutate the caller's value in place |
| `item: own String` | `keep(own item)` | Take ownership of the value |

A read-only parameter copies nothing, so a `List`, a list literal, an
`Array`, and a slice such as `numbers[1..]` all pass to a parameter declared
`List`. A `mut` parameter takes a whole `List`, or a slice such as
`mut numbers[1..]` when the function's contract guarantees it does not change
the list's length ([Chapter 13](#preconditions-and-postconditions)), as `sort` does and
`push` does not.

```truss
fn has_negative(numbers: List[Int64]) -> Bool {
  for number in numbers {
    if number < 0 {
      return true
    }
  }
  false
}

fn reset(numbers: mut List[Int64]) {
  for number in mut numbers {
    number = 0
  }
}

test "parameter modes" {
  var numbers = [3, -4, 5]
  assert has_negative(numbers)
  assert !has_negative(numbers[2..])
  reset(mut numbers)
  assert numbers == [0, 0, 0]
}
```

The `mut` at the call site is not decoration. It tells a reader of the call
which arguments may change, without opening the function. The same keyword
precedes a method's receiver when the method changes it, as in `mut
numbers.push(9)`. `for number in mut numbers` lends each element `mut` to
the loop's body.

A mode keyword applies to the longest place at the start of the expression
after it. `mut config.servers.sort()` passes `config.servers` as `mut`.

### Views

A read-only parameter does not copy its argument. It is a *view* of the
caller's value. So is a `let` bound to a place, the variable of a `for` loop,
and a range of a list:

```truss
fn tail(items: List[Int64]) -> view List[Int64]
  requires items.length() > 0
{
  items[1..]
}

test "a range views part of a list" {
  let items = [1, 2, 3, 4]
  let middle = items[1..3]
  assert middle == [2, 3]
  assert tail(items) == [2, 3, 4]
}
```

`items[1..3]` is a `List[Int64]` that owns nothing: it views two elements of
`items`. A view has every read-only method of the type that it views, and
`middle.copy()` makes a list that owns copies of the elements.

A view that a function returns, or that a field or a `var` holds, says so in
its type: `view List[Int64]` and `view String`. A `List` or a `String`
becomes a view wherever one is expected. This is Truss's one implicit
conversion.

Views come with two rules, which are what let Truss do without stored
references:

**While a view is live, what it views cannot change or move.** A view is
live until its last use:

```text
fn grow(items: mut List[Int64]) -> UInt64 {
  let middle = items[1..]
  mut items.push(9)
  middle.length()
}
```

```text
main.truss:3:7: error[ownership.mutated_while_viewed]: `items` cannot be passed `mut` while `middle`, which views it, is still live.
  |   mut items.push(9)
  |       ^^^^^

1 error
```

`push` might move the list's elements to a larger buffer, and `middle` would
then point into freed memory. Using `middle` before the `push`, and not
after it, compiles.

**A view cannot outlive its owner.** A function can return a view only of
values viewed by its parameters, as `tail` does. Returning a view of a local
variable is rejected because the local is freed at return, which would leave
a dangling view:

```text
main.truss:3:3: error[ownership.view_escapes]: This returns a view of `items`, which is dropped when the function returns, so the view would dangle. A function returns a view only of its parameters.
  |   items[1..]
  |   ^^^^^^^^^^

1 error
```

A view cannot be stored in an owned field such as `String`. A field declared
`view String` holds a view, and any record or list containing a view field
is itself a view.

### Lending methods

Some methods lend a part of their receiver instead of returning a new value.
A *lending* method writes `lends` in place of `->`:

```text
public fn List[Element].get(self, index: UInt64) lends Option[Element]
```

The lent part is the caller's to use **for the rest of the statement**, not
to keep. Binding it to a name is an error, whose fix copies the part:

```text
main.truss:2:7: error[ownership.lent_part_escapes]: This part is lent only until the statement ends, so it cannot be bound to a name. Use it in this statement, or copy it.
  |   let first = names.get(0)
  |       ^^^^^
  fix: Copy the scrutinee.
    insert ".copy()" at main.truss:2:27

1 error. `truss check --fix` fixes it.
```

Use the part within the statement, or copy it:

```truss
fn first_name(names: List[String]) -> Option[String] {
  names.get(0).map(fn(name) { name.copy() })
}

fn count_of(counts: Map[String, UInt64], word: String) -> UInt64 {
  if counts.get(word) is Some(count) {
    count
  } else {
    0
  }
}

test "using lent parts" {
  assert first_name(["Ada", "Grace"]) == Some("Ada")
  assert count_of(["the": 3], word: "the") == 3
}
```

A `Plain` part, such as the `UInt64` in `count_of`, can be bound, because
binding it copies it. Indexing a place, as in `names[0]`, gives a place, not
a lent part, so `let first = names[0]` binds a view of the element.

A temporary is dropped at the end of its statement unless a `let` binding
views it: `let middle = make_list()[1..4]` and `let trimmed = make_text().trim()`
extend their temporary's lifetime to the end of the `let`'s block. A `var`
does not extend a temporary's lifetime.

### Moving out of a place

A field can be moved out of a value with `own`, and the value is usable again
once that field is reinitialized. A `mut` parameter can be moved out of the
same way, provided it is reinitialized before the function returns.
`Option.take` works this way, leaving `None` behind:

```truss
fn take_first(names: mut List[String]) -> Option[String] {
  if names.is_empty() {
    return None
  }
  Some(mut names.remove_at(0))
}

test "taking a value leaves something behind" {
  var slot = Some("draft")
  let taken = mut slot.take()
  assert taken == Some("draft")
  assert slot == None
  var names = ["Ada", "Grace"]
  assert take_first(mut names) == Some("Ada")
  assert names == ["Grace"]
}
```

A pattern binds views of the scrutinee's fields, so a `match` cannot move a
field out of its scrutinee. `match own` moves the scrutinee into the `match`
instead, and each binding owns its field:

```truss
type Entry =
  | Empty
  | Named(name: String, count: UInt64)

fn into_name(entry: own Entry) -> Option[String] {
  match own entry {
    Empty => None
    Named(name, ..) => Some(own name)
  }
}

test "a match moves fields out of an owned scrutinee" {
  assert into_name(Entry.Named(name: "Ada", count: 1)) == Some("Ada")
  assert into_name(Entry.Empty) == None
}
```

Without `own`, `name` is a view of `entry`, and `Some(own name)` is an error.
`is` and `let ... else` take `own` the same way, as in `if own entry is
Named(name, ..)`.

### Why ownership works this way

| Bug | What prevents it |
|---|---|
| A function changes a list its caller still reads | Only a `mut` argument can change, and the call says `mut` |
| Use after free | A value is freed only when its sole owner is done with it, and no view outlives it |
| A dangling pointer into a grown list | A list cannot change while a view of it is live |
| A data race | Parallel branches cannot share a value that one of them mutates ([Chapter 14](#14-parallelism-and-concurrency)) |
| A hidden expensive copy | A non-`Plain` value copies only when `copy()` is written |

## 5. Records and Sum Types

Truss has two ways to define a type. A *record* has named fields, like a
struct. A *sum type* has variants, each of which may carry fields, like an
enum with data. Together they replace classes, structs, enums, tuples, and
null.

### Records

```truss
type Rectangle(width: UInt32, height: UInt32)
  derives Equal

test "building and reading a record" {
  let frame = Rectangle(width: 30, height: 50)
  assert frame.width == 30
  let wide = frame with (width: 60)
  assert wide == Rectangle(width: 60, height: 50)
  assert frame.width == 30
}
```

- A record is built with each field labeled, in any order. A variable named
  like a field needs no label, as in `Rectangle(width, height)`. Fields have
  no order, so a record with more than one field takes no positional
  argument.
- `frame.width` reads a field.
- `frame with (width: 60)` makes a new value with some fields replaced. The
  original does not change.
- `derives Equal` gives the type `==`. Without it, two rectangles cannot be
  compared. [Chapter 9](#deriving) lists the traits a type can derive.

A field can have a default, as a parameter can, and a type can have
constants of its own:

```truss
type Config(retries: UInt64 = 3, verbose: Bool = false)
  derives Equal

let Config.quiet: Config = Config(retries: 0)

test "defaults and type constants" {
  assert Config() == Config(retries: 3, verbose: false)
  assert Config(verbose: true).retries == 3
  assert Config.quiet.retries == 0
}
```

A record with one field takes a bare value, `UserId(7)`. Such a record is a
new type, not another name for its field's type: a `UserId` cannot be passed
where a `UInt64` is expected, which keeps IDs and counts apart.

```truss
type UserId(number: UInt64)
  derives Equal

test "a record of one field is a type of its own" {
  assert UserId(7) == UserId(number: 7)
}
```

A record pattern takes a value apart by field name. A bare name binds the
field of that name:

```truss
type Point(x: Int64, y: Int64)

fn is_on_diagonal(point: Point) -> Bool {
  let (x, y) = point
  x == y
}

test "a record pattern" {
  assert is_on_diagonal(Point(x: 2, y: 2))
  assert !is_on_diagonal(Point(x: 1, y: 2))
}
```

A *tuple type* is a record whose field order is part of the type. A list of
patterns without parentheses, after `let`, `var`, or `for`, matches its
fields by position, so each binding takes the name you choose:

```truss
tuple type Span(start: UInt64, end: UInt64)
  invariant start <= end

fn width(span: Span) -> UInt64 {
  let low, high = span
  high - low
}

test "a tuple pattern" {
  assert width(Span(2, 7)) == 5
  assert width(Span(2, end: 7)) == 5
}
```

`invariant start <= end` guarantees that no invalid `Span` can be constructed
([Chapter 13](#invariants)), so `width` needs no runtime check and cannot
overflow or panic.

- A tuple type is built as a function is called: positional arguments in
  the order of the fields, then labeled ones in any order, so `Span(2, 7)`
  is `Span(start: 2, end: 7)`.
- In parentheses, fields match by name in every record, so
  `let (start, end) = span` works and `let (low, high) = span` is an error.
- A name that belongs to another field is an error: `let end, start = span`
  would bind `end` to the field `start`, and `Span(end, start)` would put
  `end` in the field `start`.
- A map's entries, `enumerate`, and `zip` give tuple types, so a loop over
  them names the parts by position ([Chapter 7](#7-collections)).

### Methods

A method is a function whose name is its type's name, a dot, and its own
name:

```truss
type Rectangle(width: UInt32, height: UInt32)
  derives Equal

fn Rectangle.square(size: UInt32) -> Rectangle {
  Rectangle(width: size, height: size)
}

fn Rectangle.area(self) -> UInt64 {
  UInt64.from_integer(self.width) * UInt64.from_integer(self.height)
}

fn Rectangle.can_hold(self, other: Rectangle) -> Bool {
  self.width > other.width && self.height > other.height
}

fn Rectangle.rotate(mut self) {
  let width = self.width
  self.width = self.height
  self.height = width
}

test "methods" {
  var frame = Rectangle(width: 30, height: 50)
  assert frame.area() == 1500
  assert frame.can_hold(Rectangle.square(10))
  mut frame.rotate()
  assert frame.width == 50
  assert Rectangle.area(frame) == 1500
}
```

- A method whose first parameter is `self` is called on a value:
  `frame.area()`. `self` takes a mode as any parameter does: `self`,
  `mut self`, or `own self`.
- `area` returns a `UInt64`, which holds the product of any two `UInt32`s,
  so the types alone prove that the multiplication fits.
- A method without `self`, such as `Rectangle.square`, is called on the
  type. It is how Truss writes a constructor.
- Every method can also be called through its type's name, as
  `Rectangle.area(frame)`.
- A method is defined in its type's package. You cannot add methods to a
  type from another package; to extend one, write a function, or implement a
  trait ([Chapter 9](#9-generics-traits-and-laws)).

A method can have up to three overloads that differ only in the mode of
`self`, selected by the mode keyword at the call site:

```text
fn List[Element: Copyable].filter(self, keep: fn(Element) -> Bool) -> List[Element]
fn List[Element].filter(own self, keep: fn(Element) -> Bool) -> List[Element]
```

`names.filter(...)` copies the retained elements, while
`own names.filter(...)` moves them, working even for non-`Copyable` elements.

### Sum types

A sum type lists its variants:

```truss
type Message =
  | Quit
  | Move(x: Int64, y: Int64)
  | Write(text: String)
  | ChangeColor(red: UInt8, green: UInt8, blue: UInt8)

fn Message.describe(self) -> String {
  match self {
    Quit => "quit"
    Move(x, y) => "move to ${x}, ${y}"
    Write(text) => "write ${text}"
    ChangeColor(red, green, blue) => "color ${red} ${green} ${blue}"
  }
}

test "a sum type" {
  let message = Message.Move(x: 3, y: -1)
  assert message.describe() == "move to 3, -1"
  assert Message.Quit.describe() == "quit"
}
```

In an expression, a variant is qualified by its type, `Message.Move`. In a
pattern, it is written unqualified, `Move(x, y)`, because the compiler
resolves it from the scrutinee's type.

`Move(x, y)` matches by name, not by position: each bare name binds the
field it names, so `Move(y, x)` means the same. A label binds a field to
another name, in a pattern as in a construction:

```truss
type Message =
  | Quit
  | Move(x: Int64, y: Int64)

fn Message.column(self) -> Int64 {
  match self {
    Move(x: column, ..) => column
    Quit => 0
  }
}

test "a label binds a field to another name" {
  let column: Int64 = 3
  assert Message.Move(x: column, y: 0).column() == 3
}
```

#### Recursive types

A type that contains itself marks the recursive variant `indirect`, which
keeps its fields on the heap:

```truss
type Expression =
  | Number(value: Int64)
  | indirect Sum(left: Expression, right: Expression)
  | indirect Product(left: Expression, right: Expression)

fn Expression.evaluate(self) -> Option[Int64] {
  match self {
    Number(value) => Some(value)
    Sum(left, right) => left.evaluate()?.checked_add(right.evaluate()?)
    Product(left, right) => left.evaluate()?.checked_multiply(right.evaluate()?)
  }
}

test "evaluating an expression tree" {
  let tree = Expression.Sum(
    left: Expression.Number(2),
    right: Expression.Product(left: Expression.Number(3), right: Expression.Number(4)),
  )
  assert tree.evaluate() == Some(14)
}
```

`?` after an `Option` returns `None` from the function when the value is
`None`, and otherwise takes the value out. [Chapter 8](#8-error-handling)
covers it with `Result`.

### Option and Result

Truss has no null. A value that may be missing is an `Option`, and an
operation that may fail returns a `Result`. Both are sum types from the
prelude:

```text
type Option[Value] = Some(value: Value) | None
type Result[Value, Error] = Ok(value: Value) | Err(error: Error)
```

Their variants are written bare: `Some(3)`, `None`, `Ok(value)`, `Err(error)`.
Both have many methods, which `truss show Option` and `truss show Result`
list:

```truss
fn parse_port(text: String) -> Option[UInt16] {
  UInt16.parse(text).ok()
}

test "working with options" {
  assert parse_port("8080") == Some(8080)
  assert parse_port("eighty") == None
  assert parse_port("eighty").unwrap_or(80) == 80
  assert parse_port("443").map(fn(port) { port == 443 }) == Some(true)
  assert parse_port("80").is_some()
}
```

### Pattern matching

A `match` compares a value against patterns, one arm at a time:

```truss
fn status_text(code: UInt16) -> String {
  match code {
    200 => "ok"
    301 | 302 | 307 => "redirect"
    400..=499 => "client error"
    500..=599 => "server error"
    _ => "other"
  }
}

fn classify(left: Int64, right: Int64) -> String {
  match left, right {
    0, 0 => "both zero"
    0, _ => "one zero"
    _, 0 => "one zero"
    x, y if x == y => "equal"
    _, _ => "different"
  }
}

test "patterns" {
  assert status_text(302) == "redirect"
  assert status_text(503) == "server error"
  assert classify(0, right: 4) == "one zero"
  assert classify(3, right: 3) == "equal"
}
```

| Pattern | Matches |
|---|---|
| `_` | Anything, and binds nothing |
| `name` | Anything, and binds it to `name` |
| `200`, `true`, `"text"` | That literal |
| `400..=499` | An integer or character in the range |
| `301 \| 302` | Either pattern; both bind the same names |
| `Some(value)`, `Move(x, y)` | That variant, binding its fields by name |
| `Move(x: column, y)` | That variant, binding its field `x` as `column` |
| `Move(x: 0, ..)` | That variant with `x` equal to 0; `..` skips the other fields |
| `(x, y)` | A record, binding its fields `x` and `y` |
| `http.ok`, `Status.teapot` | A constant, written with its module or its type |
| `pattern if condition` | The pattern, when the guard is also true |

`match left, right` matches two values at once, one pattern for each in
every arm.

**A bare name in a pattern always binds a variable.** A constant in a
pattern is written with its module or its type, so adding a constant to a
module never changes what a pattern means. Writing a constant of the root
module bare, in a package named `lottery`, binds a new variable instead, and
the compiler says how to match the constant:

```text
main.truss:1:5: warning[usage.unused_constant]: Nothing in `lottery` uses the constant `lottery.lucky`. Delete it.
  | let lucky: Int64 = 7
  |     ^^^^^

main.truss:5:5: warning[usage.unused_variable]: `lucky` is never used. A bare name in a pattern binds a variable, which matches every value. To match the constant, write `lottery.lucky`.
  |     lucky => "lucky"
  |     ^^^^^
  fix: Write `lottery.lucky`.
    replace "lucky" with "lottery.lucky" at main.truss:5:5
  fix: Write `_`.
    replace "lucky" with "_" at main.truss:5:5

main.truss:6:5: warning[patterns.unreachable_arm]: Earlier arms already match everything this arm matches, so it is never reached. `lucky` in an earlier arm binds a variable, which matches every value. To match the constant, write `lottery.lucky`.
  |     _ => "plain"
  |     ^^^^^^^^^^^^
  fix: Write `lottery.lucky`.
    replace "lucky" with "lottery.lucky" at main.truss:5:5

3 warnings. `truss check --fix` fixes 1 of them.
```

A constant of a type, such as `Config.quiet`, is written with its type, as
in `Config.quiet => ...`.

Every `match` must be exhaustive, and unreachable arms produce a warning:

```text
main.truss:7:3: error[patterns.not_covered]: This `match` does not cover every case: `Empty` is not covered.
  |   match shape {
  |   ^^^^^^^^^^^^^
  fix: Add an arm for each missing case.
    insert "\n    Empty => todo" at main.truss:9:32

1 error. `truss check --fix` fixes it.
```

#### is

`value is pattern` is `true` when the value matches. The names the pattern
binds are in scope where the test holds: later in an `&&` chain, on the right
of `==>`, and in the block of the `if` or `while`:

```truss
fn first_long_word(words: List[String]) -> Option[UInt64] {
  if words.get(0) is Some(word) && word.length() > 3 {
    return Some(word.length())
  }
  None
}

fn sum_popped(items: own List[UInt64]) -> UInt64 {
  var remaining = own items
  var total: UInt64 = 0
  while mut remaining.pop() is Some(value)
    decreases remaining.length()
  {
    total = total.saturating_add(value)
  }
  total
}

test "is" {
  assert first_long_word(["truss", "go"]) == Some(5)
  assert sum_popped([2, 3, 5]) == 10
}
```

`decreases remaining.length()` proves that the `while` loop terminates
([Chapter 13](#termination)), and `saturating_add` clamps the sum instead of
overflowing, so `sum_popped` needs neither `RunForever` nor `Panic`.

#### let else

`let pattern = value else { ... }` binds the pattern's names for the rest of
the block, and runs the `else` block when the value does not match. The
`else` block cannot continue: it returns, breaks, continues, or stops the
program.

```truss
fn double_first(numbers: List[Int64]) -> Option[Int64] {
  let Some(first) = numbers.get(0) else {
    return None
  }
  first.checked_multiply(2)
}

test "let else" {
  assert double_first([21]) == Some(42)
  assert double_first([]) == None
}
```

A pattern in a plain `let`, a `var`, a `for`, or a lambda's parameters
matches every value of its type, as `let (x, y) = point` did. For a pattern
that can fail, use `match`, `is`, or `let ... else`.

## 6. Packages and Modules

As a program grows, you split it into modules, and modules into packages:

| Unit | What it is |
|---|---|
| Module | A directory of `.truss` files that share one namespace |
| Package | A directory with a `truss.toml` manifest, and every module under it |
| Project | A set of packages that are built together |

### Modules

**Each directory of a package that holds `.truss` files is a module.** The
files beside the manifest are the package's *root module*, which has the
package's name. A subdirectory is a module whose path adds the directory's
name:

```text
geometry/
  truss.toml
  point.truss              module geometry
  measure/
    distance.truss         module geometry.measure
```

**The files of a module share one namespace.** A function in `point.truss`
can call one in another file of the same directory by its name alone, and a
file's name says nothing about what it holds. Moving a definition to another
file of its module changes nothing.

`point.truss`:

```truss
public type Point(x: UInt32, y: UInt32)
  derives Equal

public fn origin() -> Point {
  Point(x: 0, y: 0)
}

public fn report(point: Point)
  uses Console
{
  Console.print_line("(${point.x}, ${point.y})")
}
```

`measure/distance.truss`:

```truss
use geometry

public fn manhattan(from: geometry.Point, to: geometry.Point) -> UInt64 {
  UInt64.from_integer(span(from.x, second: to.x)) + UInt64.from_integer(span(from.y, second: to.y))
}

fn span(first: UInt32, second: UInt32) -> UInt32 {
  if first > second { first - second } else { second - first }
}
```

### Paths and use

`use` imports a module, never a single name. After `use geometry.measure`,
code writes `measure.manhattan`: calls remain qualified by the module's
final segment so a reader always sees where each name comes from.

- Every path starts with a package name, even inside that package; Truss has
  no relative paths such as `super` or `self::`.
- A full path works without `use`: `geometry.measure.manhattan(...)`.
- A local variable with the same name as an imported module shadows that
  module within its scope.
- There are no import aliases. Importing two modules with the same final
  segment, or one matching a definition in the current module, is an error.
- An unused `use` produces a warning.
- Modules within a package may depend on each other cyclically.

The *prelude* is in scope everywhere without `use`. It holds built-in types,
`Option`, `Result`, `List`, `Map`, `Set`, `String`, `ExitCode`, `Path`, core
traits such as `Equal` and `Ordered`, and standard capabilities such as
`Console`. No definition can reuse a prelude name.

### Visibility

A definition is visible only within its module unless it says otherwise:

| Keyword | Visible to |
|---|---|
| *(none)* | Its own module: every file of its directory |
| `internal` | Its whole package |
| `public` | Every package |
| `public opaque` | Every package, which can name the type but cannot see, build, or match its fields |

`span` above has no keyword, so only `geometry.measure` can call it. Using
a private definition from elsewhere is an error:

```text
app/main.truss:8:54: error[resolve.not_visible]: `geometry.origin` is private to its module, so it cannot be used here.
  |   Console.print_line("${measure.manhattan(geometry.origin(), to: corner)}")
  |                                                      ^^^^^^

geometry/point.truss:4:4: warning[usage.unused_function]: Nothing in `geometry` uses the function `geometry.origin`. Delete it.
  | fn origin() -> Point {
  |    ^^^^^^

1 error and 1 warning
```

The warning comes with it: a private definition that nothing in its package
uses is dead code.

An *opaque* type hides its representation outside its package so the package
can change its fields without breaking callers. External packages construct
or inspect an opaque type only through its public functions, and a public
signature cannot mention a private or internal type.

### Packages

A package's manifest, `truss.toml`, names it and lists the packages it
depends on:

```toml
[package]
name = "app"
truss = "0.1"

[dependencies]
geometry = ["Console"]
```

- A package's name is `lower_snake_case`, or an owner and a name joined by
  `.`, such as `acme.geometry`. A package is published to the registry
  under an owner.
- A package whose root module has a `main` is a program. One without is a
  library.
- The standard library, `standard`, is in no manifest: every package may
  use it.

#### Grants

Each dependency lists the capabilities it is granted. `geometry = []`
grants none: then `geometry` can only compute, and calling any of its
functions that prints, reads files, or uses the network is an error. This is
how Truss stops a dependency from doing more than you expect:

```text
app/main.truss:9:3: error[capabilities.not_granted]: `geometry.report` uses `Console`, which the manifest does not grant `geometry`. To grant it, add "Console" to the entry for `geometry` in `truss.toml`.
  |   geometry.report(corner)
  |   ^^^^^^^^^^^^^^^^^^^^^^^^
```

The compiler checks grants at signatures, so a dependency cannot gain a
capability by any route: calling it, passing its function as a value, or
providing one of its types. No tool ever widens a grant for you.

A dependency the package never uses is a warning, and `truss check --fix`
deletes its entry.

### Projects

A manifest with a `[project]` table makes its directory a *project*. Every
package under it is built together, and one package depends on another by
its name:

```text
workshop/
  truss.toml               [project]
  geometry/
    truss.toml             [package] name = "geometry"
    point.truss
    measure/
      distance.truss
  app/
    truss.toml             [package] name = "app", depends on geometry
    main.truss
```

`app/main.truss`:

```truss
use geometry
use geometry.measure

fn main(arguments: List[String]) -> ExitCode
  uses Console
{
  let corner = geometry.Point(x: 3, y: 4)
  Console.print_line("${measure.manhattan(geometry.origin(), to: corner)}")
  geometry.report(corner)
  ExitCode.success
}
```

```text
$ truss check
$ cd app
$ truss run
7
(3, 4)
```

`truss check` in the project directory checks every package in the project.
A project manifest can also configure the per-test time limit (default 10
seconds) and the x86-64 target CPU level (`"v1"` through `"v4"`, default
`"v3"`):

```toml
[project]

[test]
time_limit = 10

[build]
x86_64_level = "v2"
```

Lower x86-64 levels support older CPUs and virtual machines; a binary built
for a level the host CPU lacks reports the missing feature at startup and
exits. A package outside any `[project]` directory is a single-package
project of its own.

### The registry

Registry packages are namespaced by owner, such as `acme.geometry`.
`truss add acme.geometry` adds a dependency with no capabilities granted and
records its version in `truss.lock`. `truss upgrade` updates dependencies,
and `truss publish 1.4.2` publishes a package once all proofs pass, no
`todo` or `echo` remains, and all deterministic tests pass.

Releases under the same package name are backwards compatible: public
definitions stay at their paths, preconditions never strengthen,
postconditions never weaken, and costs never increase. Breaking changes use
a new package name (such as `acme.geometry_v2`), allowing both versions in
one build.

## 7. Collections

The prelude has four collections, `List`, `Map`, `Set`, and `String`. The
standard library's `collections` module has more.

### Lists

A `List` is a growable sequence of elements of one type. A range of a list,
such as `numbers[1..3]`, views a run of its elements, and every read-only
method of a list works on a range.

```truss
test "building a list" {
  var numbers = [5, 3, 8]
  mut numbers.push(1)
  mut numbers.insert_at(0, item: 9)
  assert numbers == [9, 5, 3, 8, 1]
  assert mut numbers.remove_at(1) == 5
  assert mut numbers.pop() == Some(1)
  assert numbers.length() == 3
  let zeros = List.filled(0, count: 3)
  assert zeros == [0, 0, 0]
  var names: List[String] = []
  assert names.is_empty()
  mut names.push("Ada")
  assert names.length() == 1
}
```

An empty list literal does not determine its element type, so declare its
type explicitly as in `var names: List[String] = []`.

#### Reading elements

```truss
fn second(numbers: List[Int64]) -> Option[Int64] {
  if numbers.length() < 2 {
    return None
  }
  Some(numbers[1])
}

test "reading elements" {
  let numbers = [9, 3, 8]
  assert second(numbers) == Some(3)
  assert numbers.get(5) == None
  assert numbers.contains(8)
  assert numbers.index_of(3) == Some(1)
  assert numbers.sorted() == [3, 8, 9]
  assert numbers.join(", ") == "9, 3, 8"
  assert numbers[1..] == [3, 8]
}
```

- `numbers[1]` reads an element, and **the compiler proves the index is in
  bounds.** In `second`, the `if` above establishes it. When no fact shows
  that an index is in bounds, check it first with an `if`, or read the
  element with `get`, which returns `None` for an index out of bounds.
- `numbers[1..3]` is the range of the elements at 1 and 2. A range's bounds
  are proven too. `numbers[..2]` and `numbers[1..]` leave out an end.
- `truss show List` lists every method of a list.

#### Changing elements

```truss
fn zero_negatives(numbers: mut List[Int64]) {
  for number in mut numbers {
    if number < 0 {
      number = 0
    }
  }
}

test "changing elements" {
  var numbers = [3, -1, 2]
  mut numbers.sort()
  assert numbers == [-1, 2, 3]
  zero_negatives(mut numbers)
  assert numbers == [0, 2, 3]
  numbers[0] = 10
  assert numbers == [10, 2, 3]
}
```

#### Iterating

| Loop | Each iteration |
|---|---|
| `for item in items` | Reads an element, as a view |
| `for item in mut items` | Changes an element in place |
| `for item in own items` | Takes an element, moving it out of the list |
| `for index, item in items.enumerate()` | Reads each element with its position |
| `for item in items.reversed()` | Reads the elements from the last to the first |

```truss
fn longest(names: own List[String]) -> Option[String] {
  var best: Option[String] = None
  for name in own names {
    match best {
      None => best = Some(own name)
      Some(current) => {
        if name.length() > current.length() {
          best = Some(own name)
        }
      }
    }
  }
  best
}

test "iterating" {
  let numbers = [7, 8, 9]
  var positions: List[UInt64] = []
  for index, _ in numbers.enumerate() {
    mut positions.push(index)
  }
  assert positions == [0, 1, 2]
  var backwards: List[Int64] = []
  for value in numbers.reversed() {
    mut backwards.push(value)
  }
  assert backwards == [9, 8, 7]
  assert longest(["Ada", "Grace", "Alan"]) == Some("Grace")
  assert longest([]) == None
}
```

A `mut` loop changes elements but never adds or removes them, so the loop
always visits each position once.

#### Transforming a list

A list, an array, a range, and a map are *iterable*: each
implements the prelude trait `Iterable`, which gives them methods that
transform every element at once:

```truss
fn evens(numbers: List[Int64]) -> List[Int64] {
  numbers.filter(fn(number) { number % 2 == 0 })
}

fn lengths(words: List[String]) -> List[UInt64] {
  words.map(fn(word) { word.length() })
}

fn parsed(texts: List[String]) -> List[Int64] {
  texts.filter_map(fn(text) { Int64.parse(text).ok() })
}

fn longest_length(words: List[String]) -> UInt64 {
  words.fold[UInt64](0, combine: fn(longest, word) {
    if word.length() > longest { word.length() } else { longest }
  })
}

test "transforming" {
  assert evens([1, 2, 3, 4]) == [2, 4]
  assert lengths(["a", "abc"]) == [1, 3]
  assert parsed(["1", "x", "3"]) == [1, 3]
  assert longest_length(["ab", "cde"]) == 3
}
```

| Method | Result |
|---|---|
| `map(transform)` | A list of the transformed elements, as long as the original |
| `filter(keep)` | The elements for which `keep` returns `true` |
| `filter_map(transform)` | The `Some` values that `transform` returns |
| `flat_map(transform)` | The lists that `transform` returns, joined |
| `fold(initial, combine)` | One value, combined from each element in turn |

- `fn(number) { number % 2 == 0 }` is a lambda, a function written in place.
  [Chapter 10](#10-lambdas-and-function-types) covers lambdas.
- `fold[UInt64](0, ...)` gives the type argument because the literal `0`
  alone would be an `Int64`.
- **A lambda knows that its argument is an element of the collection,** and
  nothing more. In `numbers.map(fn(number) { number * 2 })`, the
  multiplication fits only when the caller's `requires` bounds every
  element. Otherwise `numbers.map(fn(number) { number.checked_multiply(2) })`
  returns `None` for each element whose double does not fit.

### Strings

Truss has one text type, `String`: growable UTF-8 text. A function that only
reads text takes a `String`, which copies nothing. A method that returns part
of a text, such as `trim` or `split`, returns a `view String`: a view of the
receiver's bytes, with every read-only method of a `String`. A `String` and
a `view String` compare with `==` directly, and `viewed.copy()` copies
a view into a new `String`.

**A string literal is a constant,** so reading it and binding it with `let`
cost nothing: the `let` views the constant's text. When an owned `String`
is needed, as in a `var`, an `own` argument, or a returned value, the
literal is copied:

```truss
fn keep(text: own String) -> String {
  text
}

test "a literal is copied where a String is owned" {
  let name = "Ada"
  assert keep(name.copy()) == "Ada"
  assert keep("Grace") == "Grace"
  var greeting = "Hello"
  mut greeting.push(", world")
  assert keep(own greeting) == "Hello, world"
}
```

A `let` of a literal is a view, so it cannot be moved. With
`keep(own name)` in place of `keep(name.copy())`:

```text
main.truss:7:19: error[ownership.not_owned]: `name` views a string literal, so it cannot be moved: its new owner would free the literal's static buffer. Copy it instead.
  |   assert keep(own name) == "Ada"
  |                   ^^^^
  fix: Copy it.
    delete "own " at main.truss:7:15
    insert ".copy()" at main.truss:7:23

1 error. `truss check --fix` fixes it.
```

#### Building text

Strings have no `+` operator. Build text with interpolation, or by pushing
onto a `var`:

```truss
fn label(name: String, count: UInt64) -> String {
  var text = "${name}: "
  mut text.push("${count}")
  mut text.push_character(Character"!")
  text
}

test "building text" {
  assert label("apples", count: 3) == "apples: 3!"
}
```

A literal has the escapes `\n`, `\t`, `\r`, `\0`, `\\`, `\"`, `\${` for the
text `${`, and `\u{e9}` for a code point. A raw string, opened and closed
with three quotes, has no escapes. When it spans lines, its indentation is
removed:

```truss
test "raw strings" {
  let poem = """
    roses are red
    violets are blue
    """
  assert poem.lines().length() == 2
  assert """C:\path\to""".length() == 10
}
```

#### Taking text apart

```truss
test "taking text apart" {
  assert "a,b,c".split(",").length() == 3
  assert "  padded  ".trim() == "padded"
  assert "two words".split_whitespace().length() == 2
  assert "hello".replace("l", replacement: "L") == "heLLo"
  assert "truss".to_uppercase() == "TRUSS"
  assert "prefix-name".strip_prefix("prefix-") == Some("name")
  assert "needle in a haystack".find("in") == Some(7)
  assert "ab".repeated(3) == "ababab"
  assert "naïve".length() == 6
  assert "naïve".character_count() == 5
}
```

**A string's `length()` is its byte length.** `ï` takes two bytes in UTF-8,
so `"naïve"` has length 6 and 5 characters. Indexing a `String` directly
(`text[0]`) is a compile error because a byte offset could split a UTF-8
code point. Use `characters()`, `bytes()`, or `graphemes()` instead.
`truss show String` lists the remaining methods.

#### Parsing

Every integer and float type has `parse`, which returns a `Result`:

```truss
test "parsing" {
  assert Int64.parse("-42") == Ok(-42)
  assert UInt8.parse("300").is_err()
  assert Float64.parse("2.5") == Ok(2.5)
}
```

### Maps

A `Map` associates keys with values. Its iteration order is the order in
which keys were first inserted, so a program that walks a map gives the same
output every run.

```truss
fn count_words(text: String) -> Map[String, UInt64] {
  var counts: Map[String, UInt64] = [:]
  for word in text.split_whitespace() {
    mut counts.update(word.copy(), default: 0, change: fn(count) {
      count = count.saturating_add(1)
    })
  }
  counts
}

fn group_by_lowercase(words: List[String]) -> Map[String, List[String]] {
  var groups: Map[String, List[String]] = [:]
  for word in words {
    let key = word.to_lowercase()
    mut groups.get_or_insert(own key, default: []).push(word.copy())
  }
  groups
}

test "maps" {
  var ports = ["http": 80, "https": 443]
  assert ports.get("https") == Some(443)
  assert ports.get("ftp") == None
  ports["ssh"] = 22
  assert ports.contains("ssh")
  mut ports.remove("http")
  assert ports.length() == 2
  var names: List[String] = []
  for name, port in ports {
    if port > 100 {
      mut names.push(name.copy())
    }
  }
  assert names == ["https"]
  let counts = count_words("the cat saw the dog")
  assert counts.get("the") == Some(2)
  assert group_by_lowercase(["Ab", "ab", "c"]).get("ab") == Some(["Ab", "ab"])
}
```

- `[:]` is an empty map, and `["http": 80]` a map literal.
- `ports["ssh"] = 22` inserts a key or replaces its value. `ports[key]`
  reads a value, and the compiler proves the key is present; `get` returns
  an `Option`.
- `update` changes the value for a key in place, inserting the default
  first when the key is missing. Its lambda takes the value `mut`. Using
  `saturating_add(1)` instead of `+= 1` keeps `count_words` free of
  `uses Panic` even though no contract bounds the per-word count.
- `get_or_insert` also inserts the default when the key is missing, then
  lends the value `mut` for the rest of the statement. `group_by_lowercase`
  pushes onto each key's list this way, with no index into a separate list.
  The key is stored in the map, so `key`, a place, is passed `own`; a
  temporary such as `word.to_lowercase()` written in the call would need no
  `own`.
- A `for` loop over a map visits its entries. Their type, `map.Entry`, is a
  tuple type, so `name, port` binds each key and value. `ports.keys()` and
  `ports.values()` visit one of the two.

A map key type must implement `Hash` and `Ordered` (`derives Equal, Hash,
Ordered` on a record or sum type).

### Sets

A `Set` holds distinct elements in insertion order:

```truss
test "sets" {
  var seen: Set[Int64] = [1, 2]
  mut seen.insert(3)
  assert seen.contains(3)
  mut seen.remove(1)
  assert !seen.contains(1)
  assert seen.length() == 2
}
```

A set literal uses `[...]` syntax when a `Set` type is expected. Inserting a
duplicate element leaves the set unchanged.

### More collections

`standard.collections` holds the rest:

| Type | Holds |
|---|---|
| `Deque` | A queue that adds and removes at both ends |
| `Heap` | A priority queue |
| `SortedMap`, `SortedSet` | A map and a set in the order of their keys |
| `BitSet` | A set of small unsigned integers, one bit each |
| `LruCache` | A map of bounded size that drops the least recently used entry |

```truss
use standard.collections

test "a deque" {
  var queue: collections.Deque[String] = []
  mut queue.push_back("first")
  mut queue.push_back("second")
  mut queue.push_front("zeroth")
  assert mut queue.pop_front() == Some("zeroth")
  assert queue.length() == 2
}
```

## 8. Error Handling

Truss has no exceptions. An operation that can fail in a way the caller
should handle returns a `Result`, and the type system makes sure the caller
handles it. An operation that would be a bug, such as an overflow or an
index out of bounds, is either proven impossible or declared with
`uses Panic`.

### Recoverable errors with Result

A function that can fail returns `Result[Value, Error]`. Its error type is
usually a sum type of its own, with a variant for each way it can fail:

```truss
type SettingError =
  | MissingEquals(line: String)
  | BadNumber(name: String, text: String)
  derives Equal

impl Display for SettingError {
  fn display(self, output: mut String) {
    match self {
      MissingEquals(line) => mut output.push("no `=` in `${line}`")
      BadNumber(name, text) => mut output.push("`${name}` is not a number: `${text}`")
    }
  }
}

type Setting(name: String, value: UInt64)
  derives Equal

fn parse_setting(line: String) -> Result[Setting, SettingError] {
  let parts = line.split_at_most("=", parts: 2)
  if parts.length() != 2 {
    return Err(SettingError.MissingEquals(line.copy()))
  }
  let name = parts[0].trim()
  let text = parts[1].trim()
  let value = UInt64.parse(text).map_error(fn(_) {
    SettingError.BadNumber(name: name.copy(), text: text.copy())
  })?
  Ok(Setting(name: name.copy(), value))
}

fn parse_settings(text: String) -> Result[List[Setting], SettingError] {
  var settings: List[Setting] = []
  for line in text.lines() {
    if line.trim().is_empty() {
      continue
    }
    mut settings.push(parse_setting(line)?)
  }
  Ok(own settings)
}

test "settings parse one per line" {
  let parsed = parse_settings("retries = 3\n\ntimeout = 30")
  assert parsed == Ok([Setting(name: "retries", value: 3), Setting(name: "timeout", value: 30)])
}

test "a line without an equals sign is an error" {
  assert parse_settings("retries") == Err(SettingError.MissingEquals("retries"))
}

fn main(arguments: List[String]) -> ExitCode
  uses Console
{
  match parse_settings("retries = 3\ntimeout = thirty") {
    Ok(settings) => {
      for setting in settings {
        Console.print_line("${setting.name} is ${setting.value}")
      }
      ExitCode.success
    }
    Err(error) => {
      Console.print_error("${error}")
      ExitCode.failure
    }
  }
}
```

```text
$ truss run
`timeout` is not a number: `thirty`
```

This example shows the parts of error handling in Truss:

- **The error type says how the function can fail.** A caller matches on
  `SettingError` and knows it has handled every case.
- **`impl Display for SettingError`** gives the error a message, so it can
  be interpolated, as `main` does. [Chapter 9](#9-generics-traits-and-laws)
  explains traits and `impl`.
- **`?` passes an error up.** After an expression of type `Result`, `?`
  returns the error from the enclosing function unchanged, and otherwise
  takes the value out of `Ok`. `parse_settings` uses it to stop at the first
  bad line.
- **`map_error` converts an error,** because `?` never converts. Applying
  `?` to `UInt16.parse` in a function that returns a `ConfigError` is an
  error:

  ```text
  main.truss:4:14: error[types.wrong_try]: `?` returns the error unchanged, so it needs the function's error type `ConfigError`, not `ParseIntegerError`. Convert it first with `map_error`.
    |   let port = UInt16.parse(text)?
    |              ^^^^^^^^^^^^^^^^^^^

  1 error
  ```

- **`Ok(own settings)` moves the list into the result.** A variant's field
  is owned, as [Chapter 4](#moving) says, so a place there is moved or
  copied.
- **`main` handles the error at the top,** printing it to standard error with
  `Console.print_error` and exiting with `ExitCode.failure`.

`?` works on `Option` too, in a function that returns an `Option`, and
`option.ok_or(error)` turns an `Option` into a `Result`. These methods
combine results without a `match`:

| Method | Result |
|---|---|
| `result.map(transform)` | `Ok` of the transformed value, or the same `Err` |
| `result.map_error(transform)` | The same `Ok`, or `Err` of the transformed error |
| `result.and_then(next)` | The `Result` that `next` returns from the value, or the same `Err` |
| `result.unwrap_or(fallback)` | The value, or `fallback` |
| `result.ok()` | `Some` of the value, or `None` |
| `result.is_ok()`, `result.is_err()` | Whether the result is `Ok` or `Err` |

### Operations that can fail

Some operations fail not because the input was bad but because the program
has a bug: an integer overflows, a divisor is zero, an index is out of
bounds, a range runs past the end of its list, or a shift amount is at least
the width of its type. In Truss, **each of these is a proof obligation, in
every function and every test.** The compiler proves the operation is safe,
or the code is an error.

You saw the overflow in [Chapter 3](#integer-overflow). Wherever the
compiler cannot prove such an operation safe, one of four changes makes the
code compile:

| Approach | Example |
|---|---|
| Establish the fact locally with an `if` | `if index < items.length() { items[index] } else { 0 }` |
| Require it of every caller with `requires` | `requires divisor != 0` |
| Call a method that returns an `Option`, a `Result`, or a clamped value | `items.get(index)`, `total.checked_add(item)`, `count.saturating_add(1)` |
| Stop the program when it fails with `uses Panic unless` | `uses Panic unless divisor != 0` |

The third approach hands the failure back as a value (or clamps it) instead
of stopping the program; the fourth lets callers that prove the condition
omit `Panic` while callers that cannot declare `uses Panic`, as the next
section shows.

`unreachable` marks code that must never execute. It is also a proof
obligation: the compiler rejects `unreachable` unless the facts on that path
prove it cannot be reached.

### Unrecoverable errors with Panic

`Panic` is a capability, so **code stops the program only where its
signature declares `uses Panic`.** A caller can see from a signature that a
call may end the program, and a server that must keep running can require
handlers whose types have no `Panic`.

`uses Panic` permits a crash. An integer operation that fails stops the
program there, as in `increment` in [Chapter 3](#integer-overflow). Indexing is still proven, so code
that should stop on a missing element writes the stop, with the checked
form of the operation:

```truss
fn third(items: List[Int64]) -> Int64
  uses Panic
{
  items.get(2).expect("the list holds at least three items")
}

fn average(total: UInt64, count: UInt64) -> UInt64
  uses Panic
{
  if count == 0 {
    Panic.crash("average requires at least one sample")
  }
  total / count
}

fn main(arguments: List[String]) -> ExitCode
  uses Console, Panic
{
  Console.print_line("${average(20, count: 4)}")
  Console.print_line("${third([1, 2])}")
  ExitCode.success
}
```

```text
$ truss run
5
panic: the list holds at least three items
  at standard/option/option.truss:270:13
  called at main.truss:4:3
  called at main.truss:20:25
$ echo $?
101
```

- **`expect(message)`** takes the value out of an `Option` or a `Result`,
  and stops the program when there is none. `third` writes
  `items.get(2).expect(...)` where `items[2]` would need a proof that the
  list is long enough.
- **`expect` declares `uses Panic unless self is Some(_)`.** A function that
  proves the value present calls `expect` without `uses Panic`. A function
  that cannot declares `uses Panic`, as `third` does.
- **The standard library's other checked functions do the same.**
  `List.remove_at` declares `uses Panic unless index < self.length()`, and
  `Duration.seconds` declares that the count of nanoseconds fits in an
  `Int64`. Code without `Panic` proves the condition; code with `Panic`
  calls them directly.
- **`Panic.crash(message)`** stops the program on purpose. The panic's
  message goes to standard error with its location and call stack, and the
  program exits with status 101. Because a crash never returns, the prover
  knows after the `if` in `average` that `count` is nonzero, so `total /
  count` compiles. In library code, write `requires count > 0` instead so
  every caller proves the precondition at compile time, or return
  `Option[UInt64]` when an empty input is a normal case.
- **A panic cannot be caught.** Catching a panic could resume execution with
  a value whose invariant was broken partway through an update. A program
  that must not stop proves that it cannot panic instead.
- **A test that calls code that may panic declares `uses Panic`**, as
  [Chapter 12](#12-writing-tests) shows.

### Choosing an approach

| Situation | Approach |
|---|---|
| Input comes from outside the program: a user, a file, or the network | Return a `Result`, and say what went wrong |
| A value may be absent as a normal case | Return an `Option` |
| Every valid value of a type must satisfy a rule | Add an `invariant` to the type so invalid values cannot be constructed |
| Every caller must establish a precondition | Add `requires` so every caller proves it at compile time |
| The code just checked the fact | Nothing: the prover already knows it |
| A general-purpose operation must serve both callers that prove its precondition and callers that accept a crash | `uses Panic unless` the condition: a caller that proves it needs no `Panic`, and a caller that cannot declares it |
| A quick script or prototype where proving safety is deferred | `uses Panic`, with `expect` or `Panic.crash` |

`expect` and `uses Panic` are convenient in scripts and prototypes, but
production and library code should avoid plain `Panic` in signatures because
it spreads to every caller. Prefer type invariants, `requires`, `Option`,
and `Result`.

## 9. Generics, Traits, and Laws

Generics let one definition work for many types. Traits say what a type can
do, and laws say what must always be true of a trait's implementations.

### Generic functions

A function's type parameters go in brackets after its name. A *bound* after
a colon says what the type must support:

```truss
fn largest[Element: Ordered + Copyable](items: List[Element]) -> Option[Element] {
  var best: Option[Element] = None
  for item in items {
    if best is Some(current) && current >= item {
      continue
    }
    best = Some(item.copy())
  }
  best
}

test "one function for many types" {
  assert largest([3, 9, 4]) == Some(9)
  assert largest(["b", "c", "a"]) == Some("c")
  assert largest([0.5, 0.25]) == Some(0.5)
}
```

`Ordered` provides the comparison operators, and `Copyable` provides
`copy()`. Inside the function, a value of type `Element` supports only the
operations its bounds declare. The compiler infers type arguments at each
call site; when inference cannot determine them, supply them in brackets, as
in `List[String].with_capacity(8)`.

Generic code is *monomorphized*: compiled separately for each instantiation,
so a generic function has the same run-time performance as a monomorphic
one.

#### Value parameters

A lowercase generic parameter is a compile-time `UInt64`, such as an array's
length:

```truss
fn last_of[count: UInt64](values: Array[Int64, count]) -> Int64
  requires count > 0
{
  values[count - 1]
}

test "a value parameter" {
  let triple: Array[Int64, 3] = [1, 2, 3]
  assert last_of(triple) == 3
}
```

`count` is available in both the body and the contract, so `values[count - 1]`
is proven in bounds when `count > 0`.

### Generic types

A type takes parameters the same way, and a method states the bounds it
needs. The method exists only for the types that meet them:

```truss
type Pair[Value](first: Value, second: Value)
  derives Equal

fn Pair[Value: Ordered].larger(self) lends Value {
  if self.first >= self.second { self.first } else { self.second }
}

test "a generic type" {
  assert Pair(first: 3, second: 8).larger() == 8
  assert Pair(first: "x", second: "y") == Pair(first: "x", second: "y")
}
```

`Pair[Value]` derives `Equal` only when `Value` implements `Equal`. `larger`
lends the larger field instead of copying it, so it works for any `Ordered`
type, not only `Copyable` ones.

### Traits

A trait declares methods that types implement. A method with a body is
*provided*: every implementation has it, and an implementation can replace
it. Only a provided method can give a parameter a default, and no
implementation replaces a method that has one, so every call reads the
default from the trait.

```truss
trait Summary {
  fn headline(self) -> String

  fn summarize(self) -> String
  {
    "Read more: ${self.headline()}"
  }
}

type Article(title: String, author: String)
type Post(author: String, text: String)

impl Summary for Article {
  fn headline(self) -> String
  {
    "${self.title}, by ${self.author}"
  }
}

impl Summary for Post {
  fn headline(self) -> String
  {
    "@${self.author}"
  }

  fn summarize(self) -> String
  {
    "@${self.author}: ${self.text}"
  }
}

fn announce[Item: Summary](item: Item) -> String {
  "New! ${item.summarize()}"
}

test "traits" {
  let article = Article(title: "Truss 1.0", author: "Ada")
  assert announce(article) == "New! Read more: Truss 1.0, by Ada"
  assert announce(Post(author: "grace", text: "hi")) == "New! @grace: hi"
}
```

- `impl Summary for Article` implements the trait for a type. `Article`
  inherits the provided `summarize`, while `Post` overrides it.
- Termination is the default: every trait method terminates unless its
  signature declares `uses RunForever` ([Chapter 13](#termination)).
- `announce[Item: Summary]` accepts any type implementing `Summary`.
- Traits do not need to be imported to call their methods; method lookup
  resolves them through the type's `impl`s.

A trait can require others: `trait Ordered: Equal` means every `Ordered`
type is `Equal` first, and a bound of `Ordered` includes `Equal`.

#### Where an impl can live

An `impl` lives in the package of the trait, of the type, or of the
outermost type of one of the trait's arguments. Your package can implement
its own trait for `Int64`, or a standard trait for its own type, but not a
standard trait for a standard type. A type has at most one `impl` of each
trait, so two packages can never disagree about which one applies.

An `impl` for a generic type states its conditions on the type's
parameters:

```truss
type Pair[Value](first: Value, second: Value)

impl Display for Pair[Value: Display] {
  fn display(self, output: mut String) {
    mut output.push("(${self.first}, ${self.second})")
  }
}

test "a conditional impl" {
  assert "${Pair(first: 1, second: 2)}" == "(1, 2)"
}
```

A dot call searches the type's own methods and the methods of every trait the
type implements from the standard library, the calling package, and its
manifest dependencies. When two traits define the same method name, qualify
the call with the trait: `Ordered.compare(first, second)`.

### Standard traits

| Trait | Gives | Usually |
|---|---|---|
| `Equal` | `==` and `!=` | Derived |
| `Ordered` | `<`, `<=`, `>`, `>=`, `compare`, `max`, `min`, `clamp` | Derived |
| `Hash` | Use as a `Map` key or a `Set` element, with `Ordered` | Derived |
| `Default` | `Type.default()` | Derived |
| `Display` | Use in `"${...}"` | Written by hand |
| `From[Source]`, `TryFrom[Source]` | `Type.from(value)`, `Type.try_from(value)` | Written by hand |
| `Add[Right]`, `Subtract[Right]`, `Multiply[Right]`, `Divide[Right]`, `Remainder[Right]`, `Negate` | The arithmetic operators | Written by hand |
| `Index`, `IndexMut`, `IndexAssign` | `collection[key]` | Written by hand ([Chapter 15](#indexing-and-looping-over-your-own-types)) |
| `Cursor` | Use in a `for` loop, one value at a time | Written by hand ([Chapter 15](#cursors)) |

`Copyable`, `Plain`, and `Storable` are traits too, but the compiler gives
them to a type from its fields, and no `impl` can.

#### Deriving

`derives` asks the compiler to write an implementation from the type's
fields:

```truss
use standard.json
use standard.serialization

type Settings(retries: UInt64 = 3, name: String = "default")
  derives Equal, Default

type Account(owner: String, balance: Int64)
  derives Equal, serialization.Serialize, serialization.Deserialize

test "derived implementations" {
  assert Settings.default() == Settings(retries: 3, name: "default")
  let account = Account(owner: "Ada", balance: 10)
  let text = json.encode(account)
  assert text == "{\"owner\":\"Ada\",\"balance\":10}"
  let decoded: Result[Account, json.Error] = json.decode(text)
  assert decoded == Ok(own account)
}
```

| Derived trait | Meaning |
|---|---|
| `Equal` | Equal variants with equal fields |
| `Ordered` | Variants in declaration order, then fields in declaration order |
| `Hash` | A hash of the fields |
| `Default` | Each field's default, or its type's `default()` |
| `serialization.Serialize`, `serialization.Deserialize` | Serialization for JSON, TOML, and other standard formats |

Deriving a trait requires every field's type to implement that trait, and
deriving `Ordered` or `Hash` also requires `Equal`.

#### Display

`Display` formats values for string interpolation by pushing text onto a
`String`:

```text
public trait Display {
  fn display(self, output: mut String)
}
```

[Chapter 8](#recoverable-errors-with-result) implemented `Display` for
`SettingError`. Every type also has built-in debug output ([Chapter
12](#echo)).

#### Operators

Arithmetic operators dispatch to traits. `a + b` calls `Add.add`, which
declares `uses Panic unless self.add_is_defined(right)` so custom types
specify when addition is defined, just as built-in integers do:

```truss
type Cents(amount: Int64)
  derives Equal, Hash, Ordered

impl Add[Cents] for Cents {
  type Output = Cents

  fn add_is_defined(self, right: Cents) -> Bool
    ensures result == (Int64.minimum <= self.amount + right.amount && self.amount + right.amount <= Int64.maximum)
    cost time O(1)
  {
    self.amount.checked_add(right.amount).is_some()
  }

  fn add(self, right: Cents) -> Cents
    uses Panic unless self.add_is_defined(right)
  {
    Cents(self.amount + right.amount)
  }
}

test "an operator of your own" {
  assert Cents(250) + Cents(100) == Cents(350)
  assert Cents(1) < Cents(2)
}
```

- `type Output = Cents` chooses the trait's *associated type*: each `impl`
  of `Add` picks the type its sums have.
- The `ensures` on `add_is_defined` tells callers exactly when the addition
  is defined, so the prover can show that `Cents(250) + Cents(100)` is. Code
  without `Panic` proves it, and code with `Panic` adds without a proof.
- `add` repeats the condition after its own `Panic unless`. When the
  condition holds, the prover shows `self.amount + right.amount` fits.
  When it fails, the `Int64` addition panics, since `add` has `Panic`.
  Arithmetic inside a contract is exact, so `self.amount + right.amount`
  there cannot overflow.
- `derives Ordered` gives `Cents` its comparisons.

### Associated types

An associated type is a type that each `impl` chooses. `Index`, which gives
`collection[key]` its meaning, has two:

```text
trait Index {
  type Key
  type Output
  fn contains_key(self, key: Self.Key) -> Bool
  fn at(self, key: Self.Key) lends Self.Output
    requires self.contains_key(key)
}
```

Generic code names an associated type through its parameter, as
`Collection.Key`, and a bound can fix one, as `Cursor[Element = Int64]`.

### Laws

A *law* is a fact that every implementation of a trait must satisfy. The
compiler proves it for each `impl`. `Equal`, for example, has the laws that
make `==` behave like equality:

```text
law reflexive(value: Self) {
  value == value
}

law symmetric(first: Self, second: Self)
  requires first == second
{
  second == first
}
```

A derived implementation automatically satisfies its trait's laws. A
hand-written `impl` must prove them so generic code can rely on them: `Map`,
for example, depends on every key type's `Equal` implementation satisfying
reflexivity, symmetry, and transitivity. Custom traits can declare laws too:

```truss
trait Combine: Equal {
  fn empty() -> Self
  fn combine(self, other: Self) -> Self

  law left_identity(value: Self) {
    Self.empty().combine(value) == value
  }
}

type Maximum(value: Int64)
  derives Equal

impl Combine for Maximum {
  fn empty() -> Maximum
    ensures result.value == Int64.minimum
  {
    Maximum(Int64.minimum)
  }

  fn combine(self, other: Maximum) -> Maximum
    ensures result.value >= self.value && result.value >= other.value
    ensures result.value == self.value || result.value == other.value
  {
    if self.value >= other.value { self } else { other }
  }
}

fn combine_all[Item: Combine](items: List[Item]) -> Item {
  var total = Item.empty()
  for item in items {
    total = total.combine(item)
  }
  total
}

test "a trait with a law" {
  assert combine_all([Maximum(3), Maximum(7)]) == Maximum(7)
}
```

**A law is proven from the contracts of the `impl`'s methods, never from
their bodies.** Without the two `ensures` clauses on `combine`, the compiler
reports that the law may not hold, even though the body satisfies it:

```text
main.truss:13:1: error[prover.law]: The law `Combine.left_identity` may not hold for `Maximum`.
  | impl Combine for Maximum {
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^

1 error
```

This rule recurs in [Chapter 13](#13-contracts-and-proofs): callers rely
only on a function's signature, never its body.

When the prover cannot deduce a law from the contracts alone, a *law proof*
supplies the steps: `proof Combine.left_identity for Maximum { ... }`
([Chapter 13](#theorems-and-proof-blocks)).

### Values of several types in one list

Generic code is compiled for each type, and a list holds values of one type.
When one list must hold values of different types, a sum type names them,
and implements the trait by passing each call on to the value it holds:

```truss
use standard.math

trait Shape {
  fn area(self) -> Float64
}

type Square(side: Float64)
type Circle(radius: Float64)

impl Shape for Square {
  fn area(self) -> Float64
  {
    self.side * self.side
  }
}

impl Shape for Circle {
  fn area(self) -> Float64
  {
    math.pi * self.radius * self.radius
  }
}

type Figure =
  | Squared(square: Square)
  | Round(circle: Circle)

impl Shape for Figure {
  fn area(self) -> Float64
  {
    match self {
      Squared(square) => square.area()
      Round(circle) => circle.area()
    }
  }
}

fn total_area[Item: Shape](shapes: List[Item]) -> Float64 {
  var total = 0.0
  for shape in shapes {
    total = total + shape.area()
  }
  total
}

test "values of different types in one list" {
  let shapes: List[Figure] = [
    Figure.Squared(square: Square(side: 2.0)),
    Figure.Round(circle: Circle(radius: 1.0)),
  ]
  assert total_area(shapes) > 7.0
}
```

- The `match` names every type the list can hold, so a new variant is an
  error at each `match` that does not handle it.
- Truss has no type that stands for "any type with this trait", such as an
  interface value in Go or `dyn Trait` in Rust.

## 10. Lambdas and Function Types

Functions are values in Truss. A function can take another function as an
argument, and a *lambda* writes a function in place.

### Lambdas

```truss
fn apply_twice(value: Int64, step: fn(Int64) -> Int64) -> Int64 {
  step(step(value))
}

fn above(numbers: List[Int64], threshold: Int64) -> List[Int64] {
  numbers.filter(fn(number) { number > threshold })
}

test "lambdas" {
  assert apply_twice(20, step: fn(value) { value / 2 }) == 5
  assert above([1, 5, 10], threshold: 4) == [5, 10]
  var scores = [10, 20, 30]
  mut scores.update_each(fn(score) { score = score / 2 })
  assert scores == [5, 10, 15]
  let halve = fn(score: Int64) { score / 2 }
  assert halve(10) == 5
}
```

- **`fn(value) { ... }` is a lambda.** Its final expression is its return
  value.
- **Parameter types flow from the call site.** `apply_twice` declares
  `step: fn(Int64) -> Int64`, so `value` is inferred as `Int64`. Type
  inference never looks inside the lambda body, so a standalone lambda such
  as `halve` must annotate its parameters (`score: Int64`). When a lambda is
  passed to a parameter, any annotation must match the parameter's type and
  mode (for example, `score: mut Int64` for `update_each`). Lambdas do not
  annotate return types.
- **A lambda captures variables from its enclosing scope read-only** (as
  `above` captures `threshold`), and cannot mutate them:

  ```text
  main.truss:4:5: error[types.not_assignable]: A lambda cannot mutate its captures, and `total` is from outside it. Return the new value instead, or use a loop.
    |     total = 1
    |     ^^^^^

  1 error
  ```

- **A lambda parameter can be `mut`** when the expected function type allows
  it (`update_each` lends each element `mut`).
- **A lambda's capabilities are inferred from its body.** Printing requires
  `Console`; a loop with no measure requires `RunForever`.
- `return` and `?` exit the lambda, not the enclosing function. `break` and
  `continue` cannot target an enclosing loop.
- Lambdas are always passed inside call parentheses.

### Function types

A function type is written `fn(Input, ...) -> Output`. Clauses on a function
type go inside parentheses:

| Type | Takes a function that |
|---|---|
| `fn(Int64) -> Int64` | Takes and returns an `Int64`, uses no capabilities, and terminates |
| `(fn(String) uses Console)` | May print |
| `(fn(String) uses RunForever)` | May run forever |
| `(fn(Item) uses generic Granted)` | May use whatever the function passed uses, as the next section explains |
| `(fn(Int64) -> Bool cost time O(1))` | Takes constant time |
| `(fn(element: Element) -> Output requires items.contains(element))` | May rely on a precondition, which the caller proves at each call |
| `(fn(count: UInt64) -> UInt64 ensures result < count)` | Promises a postcondition of each result, which the caller may rely on |

**A function type takes only functions whose capabilities its `uses`
names,** exactly as a function declaration uses only the capabilities it
declares. A function type without `uses` takes only pure functions that
terminate. A named function is a value too, and passes wherever its
signature fits:

```truss
fn is_even(number: Int64) -> Bool {
  number % 2 == 0
}

test "a named function as a value" {
  assert [1, 2, 3, 4].filter(is_even) == [2, 4]
}
```

`truss show` displays a callback's capabilities and contracts. `filter`'s
callback inherits its caller's capabilities, may rely on receiving an element
of the list, and every retained element satisfies its postcondition
([Callback contracts](#callback-contracts)):

```text
$ truss show List.filter
standard/list/elements.truss:514
public fn List[Element: Copyable].filter(
  self,
  keep: (fn(element: Element) -> Bool uses generic Granted requires self.model().contains(element)),
) -> List[Element]
  uses generic Granted
  ensures result.length() <= self.length()
  ensures forall i in 0..result.length() => keep.ensures(result.model()[i], true)
  cost time O(self.length() * (time(keep) + time(Element.copy)))
```

### Capability parameters

A function that calls a callback can pass on whatever capabilities the
callback uses, without knowing them in advance, through a *capability
parameter*:

```truss
use standard.console

fn visit_all[Item](items: List[Item], visit: (fn(Item) uses generic Granted))
  uses generic Granted
{
  for item in items {
    visit(item)
  }
}

fn print_all(names: List[String])
  uses Console
{
  visit_all(names, visit: fn(name) { Console.print_line(name) })
}

fn wait_for_each(names: List[String])
  uses Console, RunForever
{
  visit_all(names, visit: fn(name) {
    while Console.read_line() is Some(line) {
      if line == name {
        return
      }
    }
  })
}

test "a pure lambda needs no capability" {
  visit_all([1, 2, 3], visit: fn(_) {})
}

test "a printing lambda" {
  var screen = console.CapturedConsole.new()
  provide mut screen {
    print_all(["a", "b"])
  }
  assert screen.output() == "a\nb\n"
}

test "a lambda that may run forever" uses RunForever {
  var screen = console.CapturedConsole.new(input: ["x", "a", "b"])
  provide mut screen {
    wait_for_each(["a", "b"])
  }
}
```

- **`generic Granted` names a capability parameter**: a capability set filled
  in at each call site from the callback's effects. Every `generic Granted`
  in the same signature refers to the same set.
- `uses generic Granted` on `visit_all` forwards the callback's capabilities
  to callers: a pure callback needs no capability, while `print_all` requires
  `uses Console`.
- **Termination is polymorphic in the same way.** Because `RunForever` is a
  capability, `visit_all` terminates whenever its callback terminates. In
  `wait_for_each`, the callback's `while` loop requires `RunForever`, so
  `wait_for_each` must declare `uses RunForever`.

### Callback contracts

A function-typed parameter can state a postcondition on its result, and the
enclosing function's contract can reference a callback's postcondition
([Chapter 13](#13-contracts-and-proofs)):

```truss
fn pick(
  items: List[UInt8],
  choose: (fn(count: UInt64) -> UInt64 uses generic Granted requires count > 0 ensures result < count),
) -> UInt8
  uses generic Granted
  requires items.length() > 0
{
  items[choose(items.length())]
}

fn mapped(value: Option[Int64], transform: (fn(Int64) -> Int64 uses generic Granted)) -> Option[Int64]
  uses generic Granted
  ensures match value {
    Some(inner) => result is Some(output) && transform.ensures(inner, output)
    None => result is None
  }
{
  match value {
    Some(inner) => Some(transform(inner))
    None => None
  }
}

fn halved(value: Option[Int64]) -> Option[Int64]
  ensures match value {
    Some(inner) => result is Some(half) && half == inner / 2
    None => result is None
  }
{
  mapped(value, transform: fn(inner) { inner / 2 })
}

test "callback contracts" {
  assert pick([1, 2, 3], choose: fn(count) { count - 1 }) == 3
  assert halved(Some(4)) == Some(2)
}
```

- **The callback must satisfy its parameter type's `ensures`.** `pick`
  indexes with `choose`'s result, which the signature guarantees is below
  `count`. A lambda proves that from its body; a named function proves it
  from its own `ensures`.
- **`transform.ensures(inner, output)`** relates a callback's input to any
  output it may return. `mapped` propagates this relation in its postcondition,
  so `halved` deduces `half == inner / 2`.
- **It is a relation, not a function call.** An effectful callback (for
  example, one using `Random`) can return different values for the same input,
  so specifications call `transform(inner)` directly only when `transform` is
  pure.
- **Lambdas have no explicit `requires` or `ensures`:** their body is their
  contract. Use a named function when a callback needs its own contract.

### Returning and storing functions

A lambda that captures variables from its enclosing scope is a view of those
variables, so it follows the rules of [views](#views) and cannot escape the
enclosing function. A non-capturing lambda can be returned and stored:

```truss
fn parity_check() -> fn(Int64) -> Bool {
  fn(value) { value % 2 == 0 }
}

test "a returned lambda" {
  let is_even = parity_check()
  assert is_even(42)
}
```

```text
main.truss:1:4: error[ownership.view_escapes]: This returns a capturing lambda. A lambda's captured variables live in this function's stack frame, so the lambda would dangle. A function returns a view only of its parameters.
  | fn make(threshold: Int64) -> fn(Int64) -> Bool {
  |    ^^^^

1 error
```

A function-typed parameter can be called but not stored. One declared `own`
can be stored, in a field or a list, and accepts only functions that capture
nothing.

## 11. Capabilities

In most languages, any function can read a file, open a connection, or read
the clock, and nothing in its signature says so. In Truss, every effect is a
*capability*, and a function can use only the capabilities its signature
lists.

- **A function with no `uses` clause is pure.** Given the same arguments, it
  returns the same result, and it cannot touch the outside world.
- **Each caller lists the capabilities of its callees,** up to `main`, so a
  signature says everything a call can do.
- **The caller decides what each capability does.** `main` gets the real
  console and file system. A test gets fakes, so it is fast and
  deterministic.
- **A dependency can use only what its manifest grants it** ([Chapter
  6](#grants)).

### Using capabilities

A capability's methods are called through its name:

```truss
use standard.console
use standard.files

fn archive(name: String) -> Result[UInt64, SystemError]
  uses FileRead, FileWrite, Console
{
  let text = FileRead.read_text(Path.new(name))?
  FileWrite.write_text(Path.new("${name}.bak"), contents: text)?
  Console.print_line("archived ${name}")
  Ok(text.length())
}

test "fake files and a fake console" uses RunForever {
  var disk = files.MemoryFiles.new().with_text(Path.new("notes.txt"), contents: "hello")
  var screen = console.CapturedConsole.new()
  let size = provide mut disk, mut screen {
    archive("notes.txt")
  }
  assert size == Ok(5)
  assert disk.text(Path.new("notes.txt.bak")) == Some("hello")
  assert screen.output() == "archived notes.txt\n"
}

fn main(arguments: List[String]) -> ExitCode
  uses FileRead, FileWrite, Console
{
  match archive("notes.txt") {
    Ok(_) => ExitCode.success
    Err(error) => {
      Console.print_error("cannot archive notes.txt: ${error}")
      ExitCode.failure
    }
  }
}
```

**`provide implementation { body }`** runs the body with the given
implementations of capabilities. `MemoryFiles` implements `FileRead` and
`FileWrite` with files held in memory, and `CapturedConsole` implements
`Console` by recording what is printed. Both change as the code runs, so
they are provided `mut`, and the test reads them afterward. Providing a type
provides every capability it implements.

`MemoryFiles` declares that its implementations may run forever, and
providing an implementation requires the capabilities it uses. So the test
declares `uses RunForever`. That keeps the test deterministic: a test whose
`uses` names only `Panic` and `RunForever` still gets no real capability.

`main` needs no `provide`: the runtime gives it the real implementation of
every capability in its `uses` clause, and of nothing else.

### The standard capabilities

| Capability | Allows | A fake for tests |
|---|---|---|
| `Console` | Standard input, output, and error | `console.CapturedConsole` |
| `FileRead` | Opening and reading files, listing directories | `files.MemoryFiles` |
| `FileWrite` | Creating, writing, renaming, and deleting files | `files.MemoryFiles` |
| `Handles` | Using open handles: files, connections, and running programs | `files.MemoryFiles` for its files |
| `NetworkClient` | Outgoing connections and name lookups | `simulation.World` |
| `NetworkServer` | Listening for connections | `simulation.World` |
| `Clock` | The time, a monotonic clock, and sleeping | `time.FixedClock`, `time.ManualClock` |
| `Random` | Random numbers from the operating system | `random.SeededRandom` |
| `Environment` | Environment variables, the current directory, and the platform | `environment.FixedEnvironment` |
| `Processes` | Running other programs | `simulation.World` |
| `Signals` | Waiting for a signal sent to the program | `simulation.World` |
| `Tasks` | Running `concurrent` code ([Chapter 14](#concurrent-code)) | `tasks.SeededTasks` |
| `Log` | Writing to the program's log | `log.DiscardLog` |
| `Panic` | Stopping the program ([Chapter 8](#unrecoverable-errors-with-panic)) | None: a panic cannot be caught |
| `RunForever` | Running without a proof that the code ends ([Chapter 13](#termination)) | None: nothing implements it |

`simulation.World` simulates a whole machine: files, a network, processes,
and a clock, all deterministic from a seed. `truss show Console` prints a
capability's methods.

```truss
use standard.time

fn stamp(message: String) -> String
  uses Clock
{
  "${Clock.now().unix_seconds()} ${message}"
}

test "a fixed clock" {
  let clock = time.FixedClock(time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000))
  let line = provide clock {
    stamp("started")
  }
  assert line == "1700000000 started"
}
```

### Handles

A *handle* stands for something the operating system holds, such as an
open file. `FileRead.open` returns a `FileReader`, a handle, and using it
needs `Handles`:

```truss
use standard.files

fn count_lines(name: String) -> Result[UInt64, SystemError]
  uses FileRead, Handles, RunForever
{
  var reader = FileRead.open(Path.new(name))?
  var count: UInt64 = 0
  while mut reader.read_line()? is Some(_) {
    count = count.saturating_add(1)
  }
  Ok(count)
}

test "a handle on a memory file" uses RunForever {
  var disk = files.MemoryFiles.new().with_text(Path.new("a.txt"), contents: "one\ntwo\n")
  let counted = provide mut disk {
    count_lines("a.txt")
  }
  assert counted == Ok(2)
}
```

Reading until the end of a file has no termination measure, so `count_lines`
declares `uses RunForever`, while `saturating_add(1)` avoids `uses Panic` on
the counter. A handle is closed automatically on every exit path, and closing
it never fails. A handle is not `Copyable`, so it has exactly one owner.

### Implementing a capability

Any type can implement a capability, and code that uses the capability
cannot tell which implementation it got:

```truss
fn roll_die() -> UInt64
  uses Random
{
  Random.next() % 6 + 1
}

type LoadedDie(face: UInt64)

impl Random for LoadedDie {
  fn next(self) -> UInt64 {
    self.face
  }
}

test "a loaded die" {
  let rolled = provide LoadedDie(face: 4) {
    roll_die()
  }
  assert rolled == 5
}
```

An implementation's methods take `self`, or `mut self` when they change its
state. Code never calls an implementation directly, only the capability.

### Defining a capability

A capability of your own declares its methods without bodies and without
`self`:

```truss
capability Inventory {
  fn count(item: String) -> UInt64
  fn take(item: String) -> Bool
}

type StockRoom(counts: Map[String, UInt64])

impl Inventory for StockRoom {
  fn count(self, item: String) -> UInt64 {
    self.counts.get(item).unwrap_or(0)
  }

  fn take(mut self, item: String) -> Bool {
    if self.counts.get(item) is Some(count) && count > 0 {
      self.counts[item.copy()] = count - 1
      true
    } else {
      false
    }
  }
}

type ReadOnly()

impl Inventory for ReadOnly
  uses Inventory
{
  fn count(self, item: String) -> UInt64 {
    Inventory.count(item)
  }

  fn take(self, item: String) -> Bool {
    false
  }
}

fn restock_report(item: String) -> String
  uses Inventory
{
  if Inventory.take(item) { "took one ${item}" } else { "none taken, ${Inventory.count(item)} left" }
}

test "an inventory, and a narrowed one" {
  var room = StockRoom(counts: ["apple": 2])
  let first = provide mut room {
    restock_report("apple")
  }
  assert first == "took one apple"
  let second = provide mut room {
    provide ReadOnly() {
      restock_report("apple")
    }
  }
  assert second == "none taken, 1 left"
}
```

- **`ReadOnly` narrows another implementation.** Inside an implementation,
  a call of the capability it implements goes to the next provider out. So
  `ReadOnly` passes `count` on to the `StockRoom` and refuses every `take`.
  The standard library's `files.FilesWithin` narrows the file system to one
  directory the same way.
- **An implementation with a `uses` clause** can use those capabilities, and
  providing it requires them.
- **A capability method returns once** and cannot retain a view passed to it.
- **Only standard capabilities have runtime implementations.** Custom
  capabilities are provided explicitly in `main` or in tests.

## 12. Writing Tests

Tests in Truss sit beside the code they test, in any file of a module, and
`truss test` runs them. Because effects are capabilities, a test controls
everything its code can observe, so tests are deterministic: a test that
passes once passes every time, until its code changes.

### Writing a test

```truss
fn price_with_tax(cents: UInt64) -> UInt64
  requires cents + cents / 10 <= UInt64.maximum
{
  cents + cents / 10
}

test "tax is ten percent" {
  assert price_with_tax(1000) == 1100
}

test "tax rounds down" {
  assert price_with_tax(1005) == 1105
}
```

- **`test "name" { ... }`** defines a test. Name it for what it shows: the
  name is the documentation.
- **`assert condition`** fails the test when the condition is false. It
  appears only in tests and proofs. After an `assert`, the rest of the test
  can rely on the asserted fact.
- **A test is code like any other.** `truss check` type-checks and proves it,
  so the call `price_with_tax(1005)` proves the function's precondition.

```text
$ truss test
2 passed in 0.4s (check 0.0s, build 0.4s, tests 0.0s)
```

A failed test shows the `assert` that failed and where. With `1106` in
place of `1105` in the second test:

```text
$ truss test
shop "tax rounds down": failed
    assert price_with_tax(1005) == 1106
      at main.truss:12:10

1 passed, 1 failed in 0.3s (check 0.0s, build 0.3s, tests 0.0s)
```

A test that panics fails with the panic's message, and a panic ends only its
own test. A test that calls code that may panic declares `uses Panic`, and
one whose code may run forever declares `uses RunForever`, as a function
does.

### Running tests

| Command | Runs |
|---|---|
| `truss test` | Every test of the package that has no cached result |
| `truss test FILE_OR_DIRECTORY` | The tests in those files |
| `truss test --match TEXT` | The tests whose names contain `TEXT` |
| `truss test --rerun` | Every selected test, ignoring cached results |
| `truss test --timings` | The tests, then each one's duration, slowest first |

`truss test` runs the tests only after every proof passes. While debugging
a failing proof, a temporary `todo` inside a `proof` block lets you run
tests against the implementation (a test build checks each unproven
operation at run time), and `truss build` refuses any program that reaches a
`todo`. Each test has a time limit, 10 seconds unless the project's manifest
sets another, and a test that runs past it fails.

### Deterministic tests and caching

**A test provides the capabilities its code uses, or declares them.** A
test whose code prints must provide a console:

```truss
use standard.console

fn greet(name: String)
  uses Console
{
  Console.print_line("Hello, ${name}!")
}

test "greet prints a greeting" {
  var screen = console.CapturedConsole.new()
  provide mut screen {
    greet("Ada")
  }
  assert screen.output() == "Hello, Ada!\n"
}

test "a captured console supplies input" {
  var screen = console.CapturedConsole.new(input: ["first", "second"])
  let lines = provide mut screen {
    Console.read_line()
  }
  assert lines == Some("first")
}
```

Without `provide`, calling `greet("Ada")` fails with
`capabilities.not_available`. Standard input in tests is empty unless a
`CapturedConsole` supplies input.

A test whose `uses` names nothing but `Panic` and `RunForever` gets no real
capability, so its result depends only on its code: it is *deterministic*.
**`truss test` caches each passing deterministic test's result** and runs it
again only when the code it reaches changes. In a large project, `truss test`
after an edit runs only the tests the edit can affect.

### External tests

A test whose `uses` names any other capability gets the real
implementations of exactly those capabilities. It is *external*: it runs
every time, and its result is never cached.

```truss
test "the monotonic clock never goes backward" uses Clock {
  let first = Clock.monotonic()
  let second = Clock.monotonic()
  assert second >= first
}
```

Use external tests sparingly, for code whose point is the real outside
world. A test of what code prints is better written with a
`CapturedConsole`, which it can check.

### Unfinished code

`todo` stands for anything not yet written: an expression, a function's
body, or a type's definition. Code with a `todo` type-checks and is proven,
so you can write a program top-down and fill it in:

```truss
fn discount(cents: UInt64) -> UInt64 {
  todo
}

test "discounts are coming" {
  assert discount(100) == 90
}
```

`truss holes` lists every `todo` with its type, the names in scope there,
and the tests and `main` that reach it:

```text
$ truss holes
main.truss:2:3: hole of type UInt64
    in scope: cents: UInt64
    blocks: test shop "discounts are coming"
```

A test that reaches a `todo` (directly or through an unfinished constant) is
reported as *incomplete* rather than failed. `truss build` refuses any
program whose `main` can reach a `todo`, including one inside a `proof` or
`theorem`. In a development build from `truss run`, executing a `todo`
stops the program and reports its source location.

### echo

`echo expression` records the expression's debug output with its source
location and returns the value unchanged:

```truss
test "echo shows a value" {
  let cents: UInt64 = 1000
  assert cents + (echo cents / 10) == 1100
}
```

In a test, the output is attached to the test's report:

```text
$ truss test
shop "echo shows a value": passed
    main.truss:3:25: 100

1 passed in 0.1s (check 0.0s, build 0.1s, tests 0.0s)
```

Outside a test, `echo` writes to standard error. It needs no `uses` clause,
and every type supports debug output. `truss build` refuses programs whose
`main` reaches an `echo`, and packages containing `echo` cannot be
published. Because `echo` extends to the end of its expression, wrap it in
parentheses when used as an operand.

## 13. Contracts and Proofs

Every chapter so far has leaned on the prover: it showed that additions fit,
indexes are in bounds, and `match`es are complete. This chapter shows how to
state your own promises, and how to help the prover when it cannot see why
one holds.

The prover is Z3, an SMT solver. You never call it directly. `truss check`
turns each promise into a question for Z3, and reports each one Z3 cannot
prove as an error at the code that must keep it.

### Preconditions and postconditions

A `requires` clause is a *precondition*: every caller proves it. An
`ensures` clause is a *postcondition*: the function's body proves it, and
every caller may rely on it. `result` names the returned value. A
postcondition that may not hold is reported at the return that breaks it,
with a note at the clause. When a general-purpose operation must serve both
callers that prove the condition and callers that accept a crash,
`uses Panic unless` takes the place of `requires`
([Chapter 3](#integer-overflow)): a caller that proves the condition needs no
`Panic`, and a caller that cannot declares `uses Panic`.

```truss
fn double(value: Int64) -> Int64
  requires Int64.minimum <= value * 2 && value * 2 <= Int64.maximum
  ensures result == value * 2
{
  value * 2
}

fn quadruple(value: Int64) -> Int64
  requires Int64.minimum <= value * 4 && value * 4 <= Int64.maximum
  ensures result == value * 4
{
  double(double(value))
}

test "contracts" {
  assert quadruple(3) == 12
}
```

**A caller knows a function only by its signature.** The prover never looks
inside `double` when it checks `quadruple`. Without `ensures result == value
* 2`, nothing tells it that `double(value)` is small enough to pass to
`double` again, or that `quadruple` returns `value * 4`:

```text
main.truss:11:3: error[prover.requires]: `Int64.minimum <= value * 2 && value * 2 <= Int64.maximum` may not hold for this call to `double`.
  |   double(double(value))
  |   ^^^^^^^^^^^^^^^^^^^^^
  note: main.truss:2:12: This is the clause that must hold.

main.truss:11:3: error[prover.ensures]: `result == value * 4` may not hold when the function returns here.
  |   double(double(value))
  |   ^^^^^^^^^^^^^^^^^^^^^
  note: main.truss:9:11: This is the clause that must hold.

2 errors
```

This rule is what makes Truss scale. Each function is proven once, against
the signatures it calls, and an edit to a body never invalidates the proofs
of its callers.

#### Writing good contracts

State what callers need, not a copy of the body. `ensures result ==
value * 2` is the body here only because the body is a single expression. A
sorting function's useful contract is that the result is sorted and holds
the same elements, not the steps of the algorithm. Tight contracts are
short, and they leave the body free to change.

`old(expression)` is an expression's value when the function was called,
which is how a contract describes a change:

```truss
type Counter(count: UInt64)

fn Counter.increment(mut self)
  requires self.count < UInt64.maximum
  ensures self.count == old(self.count) + 1
{
  self.count += 1
}

fn add_two(counter: mut Counter)
  requires counter.count + 2 <= UInt64.maximum
  ensures counter.count == old(counter.count) + 2
{
  mut counter.increment()
  mut counter.increment()
}

test "old values" {
  var counter = Counter(count: 3)
  add_two(mut counter)
  assert counter.count == 5
}
```

A call with a `mut` argument may change every part of it, so after the call
a proof knows of the argument only what the contract states. `modifies`
names the parts that a function changes, and every other part keeps its
value:

```truss
type Tally(count: UInt64, limit: UInt64)

fn Tally.increment(mut self)
  modifies self.count
  requires self.count < self.limit
  ensures self.count == old(self.count) + 1
{
  self.count += 1
}

fn add_two_to(tally: mut Tally)
  requires tally.count + 2 <= tally.limit
  ensures tally.count == old(tally.count) + 2
{
  mut tally.increment()
  mut tally.increment()
}
```

The second call's `requires` holds because the first call keeps `limit`.
Without `modifies`, nothing would say so. A body that changes a part the
clause does not name is an error, and `truss check --fix` adds the part to
the clause. A part that the clause names and the body never changes is a
warning, whose fix removes the part.

`modifies` also narrows the borrow checker's mutation of a `mut` argument to
the listed parts while treating the whole argument as read. A caller can
keep a view of an unmodified field live across the call or pass that field
as a read-only sibling argument, while still being prevented from mutating
or moving out of unlisted fields during the call.

### Invariants

An `invariant` on a type is a fact about every value of the type:

```truss
type Percent(value: UInt8)
  invariant value <= 100

fn Percent.new(value: UInt8) -> Option[Percent] {
  if value <= 100 { Some(Percent(value)) } else { None }
}

fn Percent.complement(self) -> Percent {
  Percent(100 - self.value)
}

test "an invariant" {
  assert Percent.new(30).map(fn(percent) { percent.complement().value }) == Some(70)
  assert Percent.new(130).is_none()
}
```

- **Every construction is proven to satisfy the invariant**, including `with`
  updates, so `Percent(self.value + 1)` is a compile error unless the prover
  can show `self.value < 100`.
- **Code may rely on the invariant of every value it receives.** In
  `complement`, the prover knows `self.value <= 100`, so `100 - self.value`
  cannot underflow.
- **Invariants are proven statically, never checked at run time.**

Combining an `invariant` with an `opaque` type guarantees that external
packages can hold only valid values.

### Specifications

A *specification* is a clause, an invariant, a law, or a proof. A
specification can say more than code can:

| Form | Meaning |
|---|---|
| `forall index in 0..count => items[index] >= 0` | True for every value in a range or a collection |
| `exists item in items => item == target` | True for at least one value |
| `forall value: Int64 => value + 0 == value` | True for every value of a type |
| `condition ==> consequence` | When the condition holds, so does the consequence |
| `old(self.items)` | A value as it was when the function was called |
| `identical(first, second)` | The same value, for any type |
| `items.model()` | A collection's value as a mathematical `Sequence`, `FiniteSet`, or `FiniteMap` |

- **Arithmetic in a specification is exact.** It works on `Integer`, a type
  that exists only in specifications, so `self.count + 1` in a contract
  never overflows, and comparisons can mix integer types.
- A function called in a specification uses no capability, so it
  terminates. A function whose `uses` is a capability parameter, such as
  `map`, can be called in one with a pure lambda.
- A quantifier over a range is also an expression in code, which runs as a
  loop that stops when it knows the answer. A quantifier over a type appears
  only in specifications.

```truss
fn contains_zero(numbers: List[Int64]) -> Bool
  ensures result == (exists index in 0..numbers.length() => numbers[index] == 0)
  cost allocations == 0
{
  exists index in 0..numbers.length() => numbers[index] == 0
}

test "a quantifier in code" {
  assert contains_zero([1, 0])
  assert !contains_zero([1, 2])
}
```

### Loops

**Across a loop's iterations, the prover keeps only the facts the loop's
*invariant* states.** It reasons about one iteration at a time, so after the
first iteration it knows nothing else about the variables the loop changes.
In [Chapter 3](#integer-overflow), an accumulating sum would not compile.
This is why:

```text
main.truss:6:5: error[prover.overflow]: `total += value` may overflow `UInt64`. It can also be checked first with an `if`, or done with the checked operation.
  |     total += value
  |     ^^^^^^^^^^^^^^

1 error
```

After the first iteration, `total` may be any `UInt64`, because nothing said
otherwise. A loop invariant says how large `total` can be:

```truss
fn sum_below(limit: UInt64) -> UInt64
  requires limit * limit <= UInt64.maximum
  ensures result <= limit * limit
{
  var total: UInt64 = 0
  for value in 0..limit
    invariant total <= value * limit
  {
    total += value
  }
  total
}

fn all_positive(numbers: List[Int64]) -> Bool
  ensures result == (forall index in 0..numbers.length() => numbers[index] > 0)
{
  for index in 0..numbers.length()
    invariant forall earlier in 0..index => numbers[earlier] > 0
  {
    if numbers[index] <= 0 {
      return false
    }
  }
  true
}

test "loops with invariants" {
  assert sum_below(4) == 6
  assert all_positive([1, 2])
  assert !all_positive([1, -2])
}
```

- **An invariant holds at the start of every iteration and when the loop
  ends.** The prover checks that it holds on entry, and that one iteration
  that starts with it ends with it.
- **In a range loop's clauses, the loop variable is the next iteration's
  index:** `value` is 0 on entry, and `limit` when the loop ends. So at the
  end, `total <= limit * limit`, which is the function's `ensures`.
- `all_positive`'s invariant says every element before `index` is positive.
  When the loop ends, `index` is the length, so the invariant is the
  `ensures`.
- In the clauses of a `for` loop, `visited` is the `Sequence` of the values
  of the iterations before: the elements of a collection, or the indexes of
  a range.

### Termination

**A function terminates unless its `uses` names `RunForever`.** The compiler
proves that every loop and every recursion in such a function ends, so a
function that may hang says so in its signature. Most code needs nothing
written for this:

| Code | Termination measure |
|---|---|
| `for` loop over a range or collection | Remaining elements |
| `for` loop over a `FiniteCursor` | `remaining()` |
| `while` loop starting with a `<`, `<=`, `>`, or `>=` comparison | Distance between the two sides |
| Structural recursion on a subvalue (such as `Expression.evaluate` in [Chapter 5](#recursive-types)) | The shrinking parameter |
| Loop or recursive function with `decreases` | The `decreases` expression |
| Generic loop or function with `decreases m when C` | `m` when `C` holds; otherwise requires `RunForever unless C` |

A `decreases` clause gives a non-negative integer measure that strictly
decreases on every iteration or recursive call:

```truss
fn gcd(first: UInt64, second: UInt64) -> UInt64
  decreases second
{
  if second == 0 { first } else { gcd(second, first % second) }
}

fn halve_until_odd(value: UInt64) -> UInt64
  requires value > 0
{
  var current = value
  while current % 2 == 0
    invariant current > 0
    decreases current
  {
    current /= 2
  }
  current
}

test "terminating code" {
  assert gcd(12, 18) == 6
  assert halve_until_odd(12) == 3
}
```

A recursive function that does not shrink a structural parameter requires a
`decreases` clause, and a `while` loop with no automatic measure requires
either `decreases` or `uses RunForever`.

Automatic comparison measures still need loop invariants when the loop's
progress depends on a property across iterations. Here `power` must stay
positive so doubling brings it closer to `limit`:

```truss
fn first_power_of_two_above(limit: UInt64) -> UInt64
  requires limit <= UInt64.maximum / 2
{
  var power: UInt64 = 1
  while power <= limit
    invariant power >= 1
  {
    power *= 2
  }
  power
}

test "a loop measured by its comparison" {
  assert first_power_of_two_above(5) == 8
}
```

Without `power >= 1` in the invariant:

```text
main.truss:5:3: error[prover.termination]: This loop's measure may not decrease.
  |   while power <= limit
  |   ^^^^^^^^^^^^^^^^^^^^

1 error
```

Code that really may run forever, such as a server's loop or a loop that
reads until its input ends, declares `uses RunForever`. A function that uses
`RunForever` has no `time` clause, and cannot be called in a specification.

### Cost

A `cost` clause bounds a resource that a call uses, and the compiler proves
it from the body and from the cost clauses of the calls the body makes:

```truss
fn is_gain(change: Int64) -> Bool
  cost time O(1)
{
  change > 0
}

fn count_gains(changes: List[Int64]) -> UInt64
  cost time O(changes.length())
{
  var count: UInt64 = 0
  for change in changes
    invariant count <= visited.length()
  {
    if is_gain(change) {
      count += 1
    }
  }
  count
}

test "a cost bound" {
  assert count_gains([3, -2, 4]) == 2
}
```

**A function that a cost-bounded function calls states a cost too.** The
prover bounds a call only by the callee's `cost` clause, as it knows the
callee's result only by its `ensures`. Without `cost time O(1)` on `is_gain`,
`count_gains` proves no bound. The invariant is what keeps `count += 1` from
overflowing: a count of the iterations so far is at most the length of
`changes`.

| Clause | Promises |
|---|---|
| `cost time O(f)` | At most `c * f + d` steps, for some constants `c` and `d` |
| `cost allocations == 0` | No heap allocation |
| `cost allocated_bytes <= n` | At most `n` bytes allocated |
| `cost calls(visit) == items.length()` | Exactly one call of the parameter `visit` per item |
| `cost amortized time O(1)` | Constant time on average over a sequence of calls, as `List.push` promises |

A bound can use the parameters, their fields, pure methods, `log(n)`,
`power(base, exponent)`, and `time(visit)`, the bound of a function
parameter. `log(n)` is the smallest integer at least log₂(n + 1), so
`log(0)` is 0. The standard library states costs for every function, which
is what lets you prove your own: `truss show List.push` shows `cost
amortized time O(1)`.

#### Costs of loops

A loop needs no `cost` clause of its own when the prover can compute its
cost. The prover counts each call at the callee's stated cost, amortized
calls such as `List.push` and `List.pop` included, so this loop needs no
clause:

```truss
fn recorded_entries(entries: List[Int64]) -> List[Int64]
  cost amortized time O(entries.length())
{
  var recorded: List[Int64] = []
  for entry in entries {
    if entry == 0 {
      let _ = mut recorded.pop()
    } else {
      mut recorded.push(entry)
    }
  }
  recorded
}

test "a zero undoes the entry before it" {
  assert recorded_entries([3, 4, 0, 5]) == [3, 5]
}
```

- **Without a loop `cost` clause, the prover multiplies the iteration bound
  by a single-iteration bound.** Here the loop runs `entries.length()` times
  and each iteration costs amortized `O(1)`.
- **`cost amortized` lets the prover bill calls such as `List.push` at their
  amortized `O(1)` cost** rather than accounting for individual resize
  spikes. A plain `cost time` function can also call `List.push` on a list
  it allocates itself, because the total work across all pushes stays linear.

A loop needs a `cost` clause when that estimate fails: when it is too large,
or when one iteration's cost varies with the element or mutated state. A loop
that halves a value is the first case. It runs `O(log(value))` times, but
its measure, `remaining`, allows `value` iterations. The loop's `cost`
clause states the loop's cumulative cost so far:

```truss
fn halvings(value: UInt64) -> UInt64
  cost time O(log(value))
{
  var remaining = value
  var count: UInt64 = 0
  while remaining > 0
    invariant count + remaining <= value
    decreases remaining
    cost time O(log(value) - log(remaining))
  {
    remaining = remaining / 2
    count += 1
  }
  count
}

test "a value halves once for each bit" {
  assert halvings(0) == 0
  assert halvings(12) == 4
}
```

- **A loop's `cost` holds at the start of every iteration and when the
  loop ends,** just as an invariant does. On entry, `remaining` is `value`, so
  the bound is 0. Each iteration halves `remaining`, which lowers
  `log(remaining)` by 1 and raises the bound by 1, covering the iteration's
  constant cost. When the loop ends, `remaining` is 0, so the bound is
  `log(value)`, matching the function's bound.
- Without the clause, the prover counts up to `value` iterations, and
  `halvings` fails to prove `O(log(value))`. The invariant keeps `count += 1`
  from overflowing.
- **A nested loop whose inner bound varies per iteration is the second case.**
  The outer loop's `cost` clause can name `visited` (the `Sequence` of
  elements processed so far) to sum each iteration's work:

```truss
fn count_cells(rows: List[List[Int64]]) -> UInt64
  cost time O(rows.length() + rows.model().sum(fn(cells) { cells.length() }))
{
  var count: UInt64 = 0
  for row in rows
    cost time O(visited.length() + visited.sum(fn(cells) { cells.length() }))
  {
    for _ in row {
      count = count.saturating_add(1)
    }
  }
  count
}

test "nested loop cost" {
  assert count_cells([[1, 2], [], [3, 4, 5]]) == 5
}
```

- **A loop's `cost` is never `amortized`.** The function's own `cost` clause
  accounts for potential: in a function whose `cost` is `amortized`, a loop's
  clause counts each call at its amortized cost.

### Theorems and proof blocks

Sometimes a fact follows from what the prover knows, but too indirectly for
it to find alone. Then you write the steps down.

A `theorem` is a fact with its proof. Its `requires` are its assumptions, its
`ensures` its conclusions, and its body the proof. An empty body asks the
prover to prove it alone. Calling a theorem makes its `ensures` available.

A `proof` block inside a function holds steps of a proof: calls of
theorems, and `assert`s, which in a proof are proven, not checked at run
time. A proof block is removed from the compiled program.

```truss
theorem power_of_two_exceeds(exponent: UInt64)
  ensures power(2, exponent) > exponent
  decreases exponent
{
  if exponent > 0 {
    power_of_two_exceeds(exponent - 1)
  }
}

theorem powers_exceed(exponents: view List[UInt64])
  ensures forall i in 0..exponents.length() => power(2, exponents[i]) > exponents[i]
{
  assert forall i in 0..exponents.length() => {
    power_of_two_exceeds(exponents[i])
    power(2, exponents[i]) > exponents[i]
  }
}

fn capacity_exceeds_bits(bits: UInt64) -> UInt64
  ensures result == bits
  ensures power(2, result) > bits
{
  proof {
    power_of_two_exceeds(bits)
  }
  bits
}

fn low_bit(value: UInt64) -> UInt64
  ensures result == value % 2
{
  proof {
    assert (value & 1) == value % 2 by bit_vector
  }
  value & 1
}

test "proofs" {
  assert capacity_exceeds_bits(10) == 10
  assert low_bit(7) == 1
}
```

- **A theorem that calls itself on smaller input is a proof by induction.**
  `power_of_two_exceeds` proves `power(2, exponent) > exponent` for every
  `UInt64`, a fact the solver cannot deduce without induction.
- **A theorem called inside a quantifier proves its fact for every element,**
  as in `powers_exceed`. The prover checks the theorem's `requires` for each
  element, and the quantifier body states the conclusion.
- **`assert condition by bit_vector`** proves a fact about bitwise operations,
  treating the integers it names as bit vectors. It names only integers and
  booleans, and states as a hypothesis any surrounding fact it needs.
- **`assert condition by evaluation`** proves a fact about compile-time
  constants by running it, as the next section shows.
- **A theorem is called only in specifications and proofs.** It has no
  compiled body.

### Proving a fact by running it

Some compile-time constants, such as lookup tables computed by a helper
function, have properties that are straightforward to verify by evaluation
but tedious to prove algebraically. `assert condition by evaluation` asks the
compiler to evaluate the condition during checking; if it returns `true`, the
proof may rely on it. For ordinary functions whose postconditions can be
stated directly, write `ensures` instead of falling back on `by evaluation`.

```truss
fn count_bits(nibble: UInt64) -> UInt64 {
  var value = nibble
  var bits: UInt64 = 0
  while value > 0
    decreases value
  {
    bits = bits.saturating_add(value & 1)
    value = value >> 1
  }
  bits
}

fn build_nibble_bits() -> List[UInt64] {
  var table: List[UInt64] = []
  for nibble in 0..16 {
    mut table.push(count_bits(nibble))
  }
  table
}

let nibble_bits: List[UInt64] = build_nibble_bits()

fn nibble_popcount(nibble: UInt64) -> UInt64
  requires nibble < 16
  ensures result <= 4
{
  proof {
    assert nibble_bits.length() == 16 by evaluation
    assert forall index in 0..16 => nibble_bits[index] <= 4 by evaluation
  }
  nibble_bits[nibble]
}

test "a fact proven by evaluation" {
  assert nibble_popcount(0b1011) == 3
}
```

- **The two assertions verify the lookup table's length and element bounds**
  at compile time, so `nibble_bits[nibble]` is proven in bounds and
  `ensures result <= 4` holds without writing a bit-counting loop invariant.
- **The condition follows the rules of a constant expression:** it must be
  pure, cannot name local variables or parameters, and runs at compile time
  with zero run-time cost. If the condition evaluates to `false`, `truss
  check` reports an error.

### When the prover needs help

| The error says | Try |
|---|---|
| "may not hold" or "may overflow", and nothing about the solver | The facts in scope allow the failure: add a `requires`, an `if`, a checked or saturating operation, or (when callers should be allowed to panic) `uses Panic unless`. If the code reads a callee's result or a variable that a loop changes, add an `ensures` to the callee or an `invariant` to the loop |
| "This fails every time the code reaches it" | The facts on this path refute it, so no `proof` block about the step can help: change the code, or prove that the path is not taken |
| "The solver reached its step limit before it decided whether this holds" | Break the step into smaller ones: an `assert` in a `proof` block, or a theorem |
| An `ensures` "may not hold when the function returns here" | The path that ends at that return breaks the clause; the note points at the clause |
| A `requires` of a callee "may not hold" | Find which fact the caller lacks; the note points at the clause |
| A `forall` "may not hold", though a theorem proves its body for one value | Call the theorem in the quantifier's body, then state the body, as `powers_exceed` does |

The prover never guesses. It relies only on the facts in scope: `requires`
clauses, enclosing `if` conditions, callee `ensures` clauses, type
invariants, and loop invariants. When a proof fails, check which of those is
missing.

## 14. Parallelism and Concurrency

Truss runs code concurrently in two ways:

| Form | Purpose | Capabilities |
|---|---|---|
| `parallel` | CPU parallelism across cores | None except `Panic` and `RunForever`: a `parallel` block stays pure |
| `concurrent` | Waiting on I/O, channels, or timers | Capabilities of the enclosing function, plus `Tasks` |

Both follow the ownership rules of [Chapter 4](#4-ownership), which is why
neither can race.

### Parallel blocks

A `parallel` block runs each statement directly inside it, a *branch*, at
the same time, and ends when every branch has ended:

```truss
fn sum(numbers: List[Int64]) -> Option[Int64] {
  var total: Int64 = 0
  for number in numbers {
    total = total.checked_add(number)?
  }
  Some(total)
}

fn parallel_sum(numbers: List[Int64]) -> Option[Int64] {
  let halves = numbers.split_at(numbers.length() / 2)
  parallel {
    let left = sum(halves.first)
    let right = sum(halves.second)
  }
  left?.checked_add(right?)
}

fn halve_all(numbers: mut List[Int64]) {
  parallel for number in mut numbers {
    number = number / 2
  }
}

test "parallel code" {
  assert parallel_sum([1, 2, 3, 4]) == Some(10)
  assert parallel_sum([Int64.maximum, 1]) == None
  var numbers = [2, 4, 6]
  halve_all(mut numbers)
  assert numbers == [1, 2, 3]
}
```

- **A `let` in a branch is in scope after the block,** as `left` and `right`
  are.
- **A parallel block means what its branches would mean run in order,** so
  you can reason about it as sequential code.
- **`parallel for`** runs the iterations at the same time. Its body changes
  only its own element and its own variables.
- **A branch cannot leave the block** with `return`, `break`, `continue`, or
  `?`.

**Branches cannot race.** Any branch may read any place, but a place one
branch changes is used by no other branch:

```text
main.truss:3:9: error[ownership.data_race]: Data race: one branch of this `parallel` block mutates `numbers`, and another branch uses it.
  |     mut numbers.push(1)
  |         ^^^^^^^

main.truss:4:9: error[ownership.data_race]: Data race: one branch of this `parallel` block mutates `numbers`, and another branch uses it.
  |     mut numbers.push(2)
  |         ^^^^^^^

2 errors
```

`parallel for` can change the elements of a `List` or an `Array` in place
because each iteration gets a different element. The compiler proves two
ranges disjoint before it lets two branches change them, as in `sort(mut items[..middle])` beside `sort(mut items[middle..])`.

### Concurrent code

A `concurrent` block runs each branch as a *task*. Tasks are for waiting: a
task that waits for a file or a connection lets the others run. The
function declares `uses Tasks`:

```truss
use standard.files
use standard.tasks

fn same_contents(first: String, second: String) -> Result[Bool, SystemError]
  uses Tasks, FileRead
{
  concurrent {
    let one = FileRead.read_text(Path.new(first))?
    let two = FileRead.read_text(Path.new(second))?
  }
  Ok(one == two)
}

test "concurrent reads" uses Panic, RunForever {
  var disk = files.MemoryFiles.new()
    .with_text(Path.new("a"), contents: "abc")
    .with_text(Path.new("b"), contents: "de")
  let same = provide mut disk, tasks.SeededTasks.new(1) {
    same_contents("a", second: "b")
  }
  assert same == Ok(false)
}
```

- **Branches follow the same aliasing rules as `parallel` branches**, except
  they may use the enclosing function's capabilities and exit early.
- **A branch that leaves the block with `?`, `return`, or `break` cancels
  the others,** waits for them to end, and then leaves. Here, if the first
  read fails, the second is cancelled and `same_contents` returns the error.
- **In a cancelled task, a standard capability call that would wait returns
  at once,** with `Err(SystemError.Cancelled)`, `None`, or nothing.
  `Tasks.cancelled()` tells a task whether it is cancelled.
- **`concurrent for`** runs each iteration as a task.
- **`tasks.SeededTasks` runs tasks deterministically in tests.** Its seed
  picks one order of the tasks, so a test that passes always passes, and
  trying several seeds tries several orders. It stops the test with a panic
  when every task is waiting on another, a deadlock, and it runs the tasks
  in a loop with no measure. So a test that provides it declares
  `uses Panic, RunForever`.

### Communicating between tasks

The standard library's `tasks` module holds the tools tasks share:

| Type | For |
|---|---|
| `Channel` | Sending messages from one task to another |
| `Cell` | A value several tasks update, one at a time |
| `Counter` | A number several tasks add to |
| `Limiter` | Limiting how many tasks do something at once |
| `Pool` | Reusing expensive resources, such as connections |

```truss
use standard.tasks

fn produce_and_consume() -> List[Int64]
  uses Tasks, RunForever
{
  let channel: tasks.Channel[Int64] = tasks.Channel.new()
  concurrent {
    {
      for number in 1..=3 {
        if channel.send(number) is Err(_) {
          break
        }
      }
      channel.close()
    }
    let received = {
      var numbers: List[Int64] = []
      while channel.receive() is Some(number) {
        mut numbers.push(number)
      }
      own numbers
    }
  }
  received
}

test "a channel between two tasks" uses Panic, RunForever {
  let received = provide tasks.SeededTasks.new(7) {
    produce_and_consume()
  }
  assert received == [1, 2, 3]
}
```

The first branch is a block that sends three numbers and closes the
channel. The second receives until the channel is closed. A block is a
statement, so each can be one branch.

`send` and `receive` use `RunForever`: a task that receives from a channel
no task ever sends on or closes waits forever, so nothing proves that the
call returns. `Cell` and `Counter` hold their lock only while a callback that
uses no capability runs, so their calls terminate.

A capability implementation provided `mut` to code that uses `Tasks` handles
one call at a time: each call holds the implementation's lock from start to
end, and such an implementation can take no callback that uses a capability,
preventing deadlock. An implementation provided without `mut` needs no lock
because nothing in it changes.

## 15. Advanced Features

This chapter covers features you need less often: making your own types
work with `for` loops and `[]`, lending parts of your own values, and string
literals that the compiler checks.

### Cursors

A *cursor* gives values one at a time. It is a value of a type that
implements the prelude trait `Cursor`:

```text
trait Cursor {
  type Element
  capability Uses
  fn next(mut self) -> Option[Self.Element]
    uses Self.Uses
}
```

```truss
type Countdown(left: UInt64)

impl Cursor for Countdown {
  type Element = UInt64

  fn next(mut self) -> Option[UInt64]
    ensures (result is Some(_)) ==> self.left < old(self.left)
  {
    if self.left == 0 {
      return None
    }
    self.left -= 1
    Some(self.left)
  }
}

impl FiniteCursor for Countdown {
  fn remaining(self) -> UInt64
    ensures result == self.left
  {
    self.left
  }
}

test "a cursor" {
  var seen: List[UInt64] = []
  for value in Countdown(left: 3) {
    mut seen.push(value)
  }
  assert seen == [2, 1, 0]
}

test "a cursor's provided methods" {
  assert Countdown(left: 5).to_list() == [4, 3, 2, 1, 0]
  assert Countdown(left: 5).take(2).to_list() == [4, 3]
  assert Countdown(left: 5).skip(3).to_list() == [1, 0]
  assert Countdown(left: 4).count() == 4
  var pairs: List[String] = []
  for left, right in Countdown(left: 2).zip(Countdown(left: 3)) {
    mut pairs.push("${left}-${right}")
  }
  assert pairs == ["1-2", "0-1"]
}
```

- `next` returns `Some` of the next value, which the caller owns, or `None`
  when there are no more.
- A `for` loop over a cursor pulls it until it returns `None`. A cursor in a
  variable can be pulled again after a `break`.
- **A loop over a cursor terminates when the cursor measures itself.** Its
  type implements the prelude trait `FiniteCursor`, whose `remaining()`
  counts down: `FiniteCursor` promises that each `next` that returns `Some`
  makes `remaining()` smaller. With `impl FiniteCursor for Countdown`, that
  promise is a clause of `Countdown`'s `next`, and the body of `next` is
  proven to keep it, so the loop in the first test needs nothing more.
  Without the `impl`:

  ```text
  main.truss:19:3: error[capabilities.not_available]: This loop has no measure, so it uses `RunForever`, which is not available here. Declare it with `uses RunForever`, or give the loop a `decreases` clause, or implement `FiniteCursor` for `Countdown`.
    |   for value in Countdown(left: 3) {
    |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

  1 error
  ```

- `Cursor` provides `to_list`, `count`, `last`, `fold`, and `find`, and the
  adapters `skip`, `take`, `step_by`, `chain`, `zip`, `enumerate`, and
  `peekable`. Each adapter returns a new cursor, so they chain.
- **The provided methods that pull a cursor to its end use `RunForever`
  unless the cursor is a `FiniteCursor`.** `to_list` declares
  `uses Self.Uses, RunForever unless Self: FiniteCursor`, so the second
  test over a `Countdown` needs no `RunForever`, while a call over a
  channel's `Messages` requires it.
- **Adapters preserve finiteness when they can.** `take` always produces a
  `FiniteCursor`; `skip`, `step_by`, `enumerate`, and `zip` produce one when
  their source does (`zip` when its first cursor does). `chain` and
  `peekable` return a plain `Cursor`.
- **Generic code over cursors writes the same conditional clauses.** A
  function taking `own items` of type `Items: Cursor` declares
  `uses Items.Uses, RunForever unless Items: FiniteCursor`.
- **`capability Uses` is an *associated capability set*:** the capabilities
  that `next` uses. A cursor reading lines from a file has
  `Uses = FileRead, Handles`, and a caller over a generic cursor declares
  `uses Source.Uses`.
- **`items.cursor()`**, from the prelude trait `IntoCursor`, produces a
  finite cursor that owns a collection's elements; `for item in own items`
  pulls from it.

### Indexing and looping over your own types

A `for` loop over a non-cursor type reads it by position through a prelude
trait, while `collection[key]` calls `Index` (or `IndexMut` on the left of
an assignment):

| Syntax | Trait | Key methods |
|---|---|---|
| `for item in items` | `Iterable` | `count(self) -> UInt64`, `element(self, position: UInt64) lends Element` |
| `for item in mut items` | `IterableMut` | `element(mut self, position: UInt64) lends mut Element` |
| `for item in own items` | `IntoCursor` | `cursor(own self)` returning a cursor that owns the elements |
| `collection[key]` | `Index` / `IndexMut` | `contains_key(self, key)`, `at(self, key) lends Output` |
| `collection[key] = value` | `IndexAssign` | Inserts or replaces a key-value entry, as `Map` does |

```truss
type Board(cells: List[Bool])

impl Index for Board {
  type Key = UInt64
  type Output = Bool

  fn contains_key(self, key: UInt64) -> Bool
    ensures result == (key < self.cells.length())
    cost time O(1)
  {
    key < self.cells.length()
  }

  fn at(self, key: UInt64) lends Bool
    requires key < self.cells.length()
  {
    self.cells[key]
  }
}

impl Iterable for Board {
  type Element = Bool

  fn count(self) -> UInt64
    ensures result == self.cells.length()
  {
    self.cells.length()
  }

  fn element(self, position: UInt64) lends Bool {
    self.cells[position]
  }
}

fn filled(board: Board) -> UInt64 {
  var total: UInt64 = 0
  for cell in board
    invariant total <= visited.length()
  {
    if cell {
      total += 1
    }
  }
  total
}

test "indexing and looping over a board" {
  let board = Board(cells: [true, false, true])
  assert board[2]
  assert filled(board) == 2
}
```

- `contains_key` says which keys the board has. `at`'s `requires` must
  follow from the trait's `requires self.contains_key(key)`, and the
  `ensures` on `contains_key` is what lets the prover see that it does.
- `Iterable` declares `element` with `requires position < self.count()`,
  and `count`'s `ensures` turns that into a bound on `cells`. Without it,
  the prover knows nothing about what `count` returns.
- `Board` also gets `Iterable`'s `map`, `filter`, and `fold`.
- `IndexAssign` gives `collection[key] = value` its meaning for a type, such
  as a `Map`, that inserts keys rather than lending a place for them.

### Lending methods of your own

A method that hands out a part of its receiver *lends* it. The caller uses
the part for the rest of its statement:

```truss
type Item(name: String, count: UInt64)

type Shelf(items: List[Item])

fn Shelf.first_item(mut self) lends mut Item
  requires self.items.length() > 0
  ensures self.items.length() == old(self.items.length())
{
  mut self.items[0]
}

test "a lent part" {
  var shelf = Shelf(items: [Item(name: "pen", count: 1)])
  mut shelf.first_item().count = 5
  assert shelf.items[0].count == 5
}
```

- `lends mut Item` lends the part `mut`, and the body writes `mut` on the
  place it lends.
- No code of the method runs after it lends.
- A clause of a lending method that mentions `result` and not
  `final(result)` holds when the method lends, and every other clause
  holds when the lend ends. The `ensures` here promises that the shelf
  keeps its length while the caller changes the item, so the test can still
  index it afterward.
- In an `ensures`, `final(result)` is the part as the caller left it.
- A lending method is not a value: a function type cannot lend, since its
  caller could keep the part too long.

### Tagged templates

A string literal can be *tagged* with a type, which turns the literal into a
value of that type. The compiler checks the literal's text when the code is
compiled:

```truss
use standard.html
use standard.regex

fn greeting_page(name: own String) -> html.Html {
  html.Html"<p>Hello, ${own name}</p>"
}

test "tagged templates" {
  let word = regex.Regex"[a-z]+"
  assert word.is_full_match("truss")
  assert !word.is_full_match("Truss")
  let page = greeting_page("<script>")
  assert page.text() == "<p>Hello, &lt;script&gt;</p>"
}
```

- `regex.Regex"[a-z]+"` is a regular expression, checked when the code is
  compiled. An invalid one is a compile error:

  ```text
  main.truss:4:14: error[prover.assertion]: The call to `Regex.is_valid_template` that `regex.Regex"[a-z"` makes may not give `true`. This fails every time the code reaches it.
    |   let word = regex.Regex"[a-z"
    |              ^^^^^^^^^^^^^^^^^

  1 error
  ```

- `html.Html"..."` escapes each interpolated value, so text from a user
  cannot become markup. A tag decides how its interpolations are converted,
  which is how a SQL tag would keep a query safe from injection.
- The standard library's tags include `regex.Regex`, `html.Html`,
  `url.Url`, `json.Value`, `files.Glob`, `processes.Command`,
  `http.Route`, and `time.Layout`.
- A template can be the value of a constant, as in
  `let word: regex.Regex = regex.Regex"[a-z]+"`. The compiler then builds
  the value once, and the program holds it as data.
- `Character"é"` and `UInt8"\n"` use the same syntax, and are checked to
  hold exactly one character.

To define a custom template tag, implement the prelude trait `FromTemplate`:
`is_valid_template` validates the literal segments at compile time, and
`from_template` constructs the value from the validated template and its
converted interpolations (`truss show FromTemplate`).

## Appendix A: Keywords

These words are reserved everywhere and cannot be names:

```text
assert break capability concurrent continue cost decreases derives echo else
ensures exists false fn for forall if impl in indirect internal invariant is law
lends let match modifies mut opaque own parallel proof provide public requires
return self Self test theorem todo trait true type unless unreachable use uses
var view when while with
```

These are reserved for later use, and are an error if written:

```text
as async await const defer extern loop macro static unsafe where
```

These words have a meaning only in the places shown, and are ordinary names
elsewhere:

| Words | Meaning |
|---|---|
| `amortized`, `time`, `allocations`, `allocated_bytes`, `calls`, `O`, `potential` | The words of a `cost` clause |
| `result` | The return value, in `ensures` and `cost` |
| `old(expression)` | A value when the function was called, in a specification |
| `identical(first, second)` | Identity, in a specification |
| `visited` | The values a loop has visited, in a loop's clauses |
| `final(result)` | The lent part as the caller left it, in a lending method's `ensures` |
| `log(n)`, `power(base, exponent)` | Functions on exact integers, in a specification |
| `by bit_vector`, `by evaluation` | After an `assert`'s condition |
| `generic` | In a `uses` list, before the name of a capability parameter |
| `tuple` | Before `type`, to declare a tuple type |

## Appendix B: Operators

From the tightest binding to the loosest:

| Operators | Meaning |
|---|---|
| `.field`, `.method()`, `[index]`, `(arguments)`, `?`, `with (...)` | Access, call, and propagate an error |
| `-a`, `!a`, `~a`, `mut place`, `own place` | Negation, logical not, bitwise not, modes |
| `*`, `/`, `%` | Multiplication, division rounding toward zero, remainder with the sign of the left side |
| `+`, `-` | Addition and subtraction |
| `..`, `..=` | Ranges, excluding and including the end |
| `==`, `!=`, `<`, `<=`, `>`, `>=`, `is` | Comparison and pattern test |
| `&&`, `\|\|` | Logical and and or, which evaluate the right side only when needed and do not mix |
| `==>` | Implication |

- **Precedence is a partial order.** Bitwise operators `&`, `|`, `^`, `<<`,
  and `>>` combine only with themselves, `&&` and `||` do not mix, and
  comparisons, `is`, ranges, and `==>` do not chain. Each of those needs
  parentheses, and the compiler offers a fix that adds them.
- **Strings have no operators** but comparison: no `+`, no indexing.
- `a += b`, and the other compound assignments with `-`, `*`, `/`, `%`, `&`,
  `|`, `^`, `<<`, and `>>`, are statements.
- These sequences are errors, because other languages give them a meaning
  Truss does not: `//`, `/*`, `#`, `;`, `'`, `` ` ``, `@`, `++`, `--`,
  `===`, and `!==`.

## Appendix C: The truss Command

| Command | Effect |
|---|---|
| `truss new NAME` | Create the package `NAME` in a new directory |
| `truss check` | Report every diagnostic of the packages and of the packages they depend on |
| `truss check --fix` | Apply every fix that is its diagnostic's only fix, check again, and repeat |
| `truss test [PATH...]` | Check the packages, then run the tests without a cached result |
| `truss test --match TEXT` | Run only the tests whose names contain `TEXT` |
| `truss test --rerun` | Run the selected tests, ignoring cached results |
| `truss test --timings` | List each test's duration, slowest first |
| `truss run [ARGUMENT...]` | Build the program for development and run it; `--` goes before the arguments when the first starts with `-` |
| `truss run --release [ARGUMENT...]` | Build as `truss build` does, then run |
| `truss build [-o PATH]` | Build the program for release, refusing one whose `main` reaches a `todo` or an `echo` |
| `truss holes [PATH...]` | List every `todo` with its type, the names in scope, and the tests and `main` that reach it |
| `truss show PATH...` | Print the signatures of a package, module, type, or definition; `--body` prints whole definitions |
| `truss explain FILE:LINE:COLUMN` | Describe the name or expression at a position: its meaning, its type, and its definition's signature |
| `truss dependents NAME` | List the definitions that use a definition |
| `truss dependencies NAME` | List the definitions that a definition uses |
| `truss rename FROM TO` | Rename a definition, method, or module, and every reference to it |
| `truss add PACKAGE...` | Add registry packages as dependencies, granted nothing |
| `truss upgrade [PACKAGE...]` | Move registry packages to their newest versions |
| `truss publish VERSION` | Publish the package to the registry as `VERSION`, such as `1.4.2` |
| `truss status` | List the databases the background process holds |
| `truss stop` | Stop the background process |

- **Every command** takes `-C DIRECTORY`, to run as if from that directory,
  and `--json`, to print one JSON document in place of the report.
- **Diagnostics are colored** when standard error is a terminal. Setting
  `NO_COLOR` to any value but the empty string turns the color off.
- **The exit status** is 0 when the code has no error, 1 when it has one,
  and 2 when the command could not run.
- **The commands share a background process** that keeps the project's
  checked state in memory so incremental checks are fast. `--no-server`, or
  `TRUSS_NO_SERVER=1`, runs a command in its own process instead.
- **`TRUSS_CC`** names the C compiler, and **`TRUSS_Z3`** names the Z3
  executable.
- **Target CPU levels** for x86-64 builds are configured under `[build]` in
  the project manifest ([Projects](#projects)).
- **Release builds include debug line tables and frame pointers**, so
  debuggers and profilers attribute machine code to Truss source lines.

`truss show` takes a path to any definition, including the standard
library's, and a prelude name alone:

| To find | Run |
|---|---|
| A prelude type and its methods | `truss show String`, `truss show List`, `truss show Map` |
| One method | `truss show String.split` |
| A capability's methods | `truss show Console` |
| A module's public definitions | `truss show standard.json` |
| A whole definition, body and all | `truss show standard.console.strip_styles --body` |

Built-in integer methods live on `FixedWidthInteger`, `SignedInteger`, and
`UnsignedInteger` (`truss show FixedWidthInteger` or
`truss show Int64.checked_add`). Show one standard module at a time rather
than all of `standard`.

## Appendix D: The Standard Library

Every module is used as `use standard.name`, then `name.Item`.

| Module | Holds |
|---|---|
| `arguments` | A command-line parser with flags, values, subcommands, and help text |
| `base32`, `base64`, `hex` | Encoding bytes as text and back |
| `binary` | Encoding and decoding binary formats in either byte order |
| `checksum` | CRC, Adler, and xxHash checksums |
| `collections` | `Deque`, `Heap`, `SortedMap`, `SortedSet`, `BitSet`, and `LruCache` |
| `compression` | Compressing and decompressing data |
| `console` | `CapturedConsole`, terminal colors and styles, and reading a secret |
| `cron` | Parsing cron schedules and running work on them |
| `cryptography` | Hashing, message authentication, ciphers, signatures, and key agreement |
| `csv` | Reading and writing CSV |
| `cursors` | The cursor adapters: `Skip`, `Take`, `Zip`, `Chain`, `Enumerate`, `Peekable`, `StepBy` |
| `der`, `x509`, `jwk`, `jwt` | Certificates, keys, and tokens |
| `environment` | `FixedEnvironment`, and the platform, architecture, and well-known directories |
| `files` | `MemoryFiles`, `FilesWithin`, file handles, metadata, globs, and helpers such as `copy` and `create_directories` |
| `html` | The `Html` template, escaping, and sanitizing |
| `http` | An HTTP client and server, routes, cookies, forms, and CORS and CSRF policies |
| `json` | Parsing, encoding, and decoding JSON, and the `json.Value` template |
| `list`, `map`, `set` | `List`, `Map`, and `Set`, which are in the prelude |
| `log` | Logging, with levels, fields, `ConsoleLog`, and `DiscardLog` |
| `mail` | Sending mail over SMTP |
| `math` | `BigInteger`, `Decimal`, and statistics such as `mean` and `median` |
| `metrics` | Counters, gauges, and histograms |
| `network` | Connections, listeners, datagrams, and IP addresses |
| `otp`, `password` | One-time passwords and password hashing |
| `processes` | Running programs, with the `Command` template |
| `random` | `below`, random bytes, `Generator`, and `SeededRandom` |
| `regex` | The `Regex` template and matching |
| `serialization` | The `Serialize` and `Deserialize` traits that every format shares |
| `simulation` | `World`, a deterministic simulated machine for tests |
| `specification` | `Sequence`, `FiniteSet`, and `FiniteMap`, the types of specifications |
| `streams` | Buffered readers and writers over handles |
| `tasks` | `Channel`, `Cell`, `Counter`, `Limiter`, `Pool`, `SeededTasks`, and `with_timeout` |
| `text` | `String`, `Parse`, and `FromTemplate` |
| `time` | `Instant`, `Duration`, dates, time zones, layouts, `FixedClock`, and `ManualClock` |
| `tls` | TLS clients and servers |
| `toml` | Parsing, encoding, and decoding TOML |
| `trace` | Trace context for distributed tracing |
| `unicode` | Character categories, normalization, case folding, and display width |
| `url` | Parsing and building URLs, and the `Url` template |
| `uuid` | UUIDs: random, time-ordered, and from names |
