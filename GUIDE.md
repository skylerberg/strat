# The Strat Programming Language

## Introduction

Strat is a statically verified programming language. When `strat check` accepts
a program, no integer overflows, no index is out of bounds, no value is used
after free, no two concurrent branches race on the same value, and every function
satisfies its contract and terminates. Every effect (I/O, randomness, panicking,
divergence) is an explicit *capability* in the function signature.

Four rules define the language:

- **Signature-isolated verification.** Each definition is checked alone against
  the signatures it calls: types, capabilities, contracts, and costs. Callers
  rely only on signatures, never bodies.
- **No mutable aliasing.** Values have a single owner and are freed when their
  owner goes out of scope, with no garbage collector and no lifetime
  annotations. Functions mutate only `ref` parameters.
- **Effects are capabilities.** Functions declare effects with `can` (a
  function with no `can` clause is pure). Tests substitute in-memory fakes with
  `provide`, making test runs deterministic and cacheable.
- **Fallible operations are proof obligations.** Arithmetic overflow, division
  by zero, out-of-bounds indexing, and invalid shifts must be ruled out by
  contracts/control flow or handled explicitly. Crashing requires `can panic`.

Strat has no comments; intent lives in compiler-checked names, contracts,
invariants, theorems, and tests.

CI checks and proves every `strat` code block below, and runs its tests, as a
standalone package. Plain text blocks show commands, output, or rejected code
with diagnostics.

### Contents

1. [Toolchain and Basics](#1-toolchain-and-basics)
2. [Types, Invariants, and Pattern Matching](#2-types-invariants-and-pattern-matching)
3. [Ownership and Views](#3-ownership-and-views)
4. [Collections](#4-collections)
5. [Contracts and Termination](#5-contracts-and-termination)
6. [Error Handling, Capabilities, and Testing](#6-error-handling-capabilities-and-testing)
7. [Packages and Modules](#7-packages-and-modules)
8. [Generics, Reflection, and SIMD](#8-generics-reflection-and-simd)
9. [Lambdas and Function Types](#9-lambdas-and-function-types)
10. [Concurrency](#10-concurrency)
11. [Proof Engineering and Cost Bounds](#11-proof-engineering-and-cost-bounds)

Appendix: [The strat Command](#appendix-the-strat-command).

## 1. Toolchain and Basics

### Setup and commands

The `strat` binary checks, tests, builds, and runs Strat code on Linux (x86-64
and ARM64), macOS (ARM64) and Windows (x86-64 and ARM64). The prover uses Z3 5.3.3 (`z3` on `PATH`,
override with `STRAT_Z3`). The default Linux targets use glibc 2.34 or later. The Linux targets
ending in `-musl` use the musl dynamic loader.

Strat compiles the scheduler and test runner directly on each native target.
Neither requires a C compiler. Each release includes the native bindings for
`standard.sqlite`, which uses the system SQLite shared library. Packages that supply
C code or bind C headers require `clang` or `cc` on `PATH` (override with
`STRAT_CC`).

`install.sh` installs the latest release into `~/.strat`:

```text
$ curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

```text
$ strat new hello && cd hello
```

`strat new` creates a manifest `strat.toml` and `root.strat`:

```toml
[package]
name = "hello"
strat = "0.1"
```

```strat
import standard.console

fun main(arguments: List[String]) -> ExitCode
  can console.print_line
{
  console.print_line("Hello, world!")
  ExitCode.success
}
```

- `fun main` takes either no parameters or a `List[String]` of command-line
  arguments (starting with the program name), and returns `Unit` (exit status
  `0`) or an `ExitCode`.
- `ExitCode.code` and `processes.ExitStatus.Exited.code` are `UInt32`.
  Windows preserves all 32 bits through `processes.run`, `Child.wait` and
  `strat run`. POSIX reports the low eight bits of a normal exit, so
  `ExitCode(256)` reports success there. Code that passes a `UInt8` variable
  to either constructor must now widen it with
  `standard.numbers.integers.from_integer`. Field access and pattern matching
  now produce a `UInt32`. Use `standard.numbers.integers.try_from_integer`
  when a consumer needs a `UInt8`.
- `can console.print_line` declares the I/O capability; without it, `strat check`
  rejects the call.
- The final expression of a block is its return value. Strat has no semicolons:
  line breaks end statements except inside `(...)` or `[...]`, or when the next
  line continues an expression (such as `+`, `&&`, `.`, or `else`).

Run `strat check` to verify, `strat test` to run tests, `strat run` to build
and run, `strat build` for an executable (add `--release` for an optimized release binary), and `strat-show PATH` to inspect
signatures. Single-file programs need no manifest: `strat run hello.strat`
checks, builds, and runs the file directly, and `check`, `build`, `test`, and
`install` accept a `.strat` file the same way.

### Diagnostics

```text
error[capabilities.not_available]: this call uses `console.print_line`, which is not available here; add `can console.print_line`, or `provide` an implementation
 --> root.strat:5:3
  |
5 |   console.print_line("Hello, world!")
  |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

1 error
```

Any error (including a failed proof) stops `run`, `test`, and `build`.

### Variables, constants, and naming

- `val` binds an immutable variable; `var` binds a mutable variable.
- Values, functions, fields, and modules use lowercase identifiers
  (`[a-z][a-z0-9_]*`), written in `lower_snake_case` by convention. Keywords
  may also name fields, methods, and packages (such as `item.view`).
- Types, variants, bounds, and capabilities use `UpperCamelCase`
  (`[A-Z][a-zA-Z0-9]*`).
- A local binding shadows an earlier binding of the same name until the
  end of its scope. In `val x = f(x)`, the argument refers to the previous
  `x`. Each parameter list, pattern, or set of concurrent branches must
  bind distinct names.
- **Unused non-`Unit` expression values** are errors (use `val _ = expr` to
  discard explicitly). `strat-lint` reports unused bindings, imports,
  capabilities, dependencies, unreachable code, and `todo` holes.
- `test "name" { ... }` defines a test run by `strat test`, using `assert` to
  check conditions.

A top-level `val` declares a compile-time constant with an explicit type,
evaluated from a pure, terminating expression into read-only static data.
Referencing another constant during initialization yields a fresh copy, so
passing it as `move` does not affect the original. Array lengths accept `UInt64`
constant expressions.

```strat
val seconds_per_hour: UInt64 = 60 * 60

fun to_seconds(hours: UInt64) -> UInt64
  requires hours * 60 * 60 <= UInt64.maximum
{
  hours * 60 * 60
}

val seconds_per_day: UInt64 = to_seconds(24)

test "variables and constants" {
  val width = 5
  var area = width * 3
  area += 1
  assert area == 16
  assert seconds_per_hour == 3600
  assert seconds_per_day == 86400
}
```

### Primitive types and conversions

Integer literals default to `Int64` unless given an expected type, as in
`val small: UInt8 = 3`. When an integer literal appears where a float is
expected (`val half_turn: Float64 = 180`), it must be exactly representable in
that float type. An empty collection requires an expected type, as in
`var names: List[String] = []`.

| Type | Notes |
|---|---|
| `Int8`, `Int16`, `Int32`, `Int64` | Signed integers; integer literals default to `Int64` |
| `UInt8`, `UInt16`, `UInt32`, `UInt64` | Unsigned integers; sizes and lengths are `UInt64` |
| `Float32`, `Float64` | IEEE 754 floats (never panic: `/ 0.0` produces infinity/NaN); default `Float64` |
| `Bool` | `true` or `false`; no implicit truthiness |
| `Character` | Unicode scalar value; tagged literal `Character"é"` |
| `String` | UTF-8 text; `"${expr}"` interpolation; no `+` operator |
| `Unit` | Single value `Unit`; the return type when `->` is omitted |
| `Never` | Uninhabited type of diverging expressions (`return`, `break`, `continue`) |
| `Array[Element, count]` | Fixed-size inline array; literal `[a, b, c]` when an array type is expected |

**Integer types never convert implicitly.** Use `standard.numbers.integers`
for conversions. `from_integer` requires a proof that the value fits or the
`panic` capability. `try_from_integer` returns a `Result`. The operator
`value fits Target` tests whether a numeric value is in range of a fixed-width
integer type, and `sizeof(T)` gives the byte size of `T` as a `UInt64`. The
module also provides `to_float64`, `to_float32`, and `try_from_float64`.

```strat
import standard.core
import standard.numbers.integers

test "primitives and conversions" {
  val mask: UInt8 = 0b1010_0101
  val color: UInt32 = 0xFF8800
  val permissions: UInt16 = 0o755
  val wide: UInt64 = integers.from_integer(mask)
  val flags: Array[Bool, 3] = [true, false, true]
  val narrowed: Result[UInt8, core.ConversionError] = integers.try_from_integer(wide * 2)
  assert color == 16746496 && permissions == 493
  assert wide == 165 && integers.to_float64(wide) == 165.0
  assert narrowed.is_err() && !(wide * 2 fits UInt8) && sizeof(UInt32) == 4
  assert Character"é" != Character"e" && flags[2]
}
```

### Functions and control flow

- Arguments are passed in parameter order and evaluated left to right; optional
  labels must match the parameter at that position (`resize(image, width: 800, height: 600)`).
- Assignment evaluates target indices first, then the right-hand side, and
  writes the target element; compound assignment (`place += value`) reads
  `place` before evaluating `value`.
- Clauses (`can`, `modifies`, `requires`, `ensures`, `decreases`, `cost`) sit
  between the signature and `{`.
- Definition order in a file does not matter. Functions cannot be overloaded.
- `if` is an expression (both branches must share a type when used as a value;
  `if` without `else` has type `Unit`).
- `while` and `for` (`0..n` exclusive, `1..=n` inclusive) are statements with
  `break` and `continue`; `while true` with no `break` has type `Never`.
- `match` must be exhaustive (`_` is the wildcard).
- Operator precedence is a partial order: bitwise operators, `&&`/`||`, and
  comparisons do not mix or chain without explicit parentheses.

```strat
fun greeting(name: String, punctuation: String) -> String {
  "Hello, ${name}${punctuation}"
}

fun describe_count(count: UInt64) -> String {
  match count {
    0 => "none"
    1 => "one"
    2..=9 => "a few"
    _ => "many"
  }
}

test "functions and control flow" {
  assert greeting("Ada", "!") == "Hello, Ada!"
  assert greeting("Ada", punctuation: "?") == "Hello, Ada?"
  assert describe_count(5) == "a few"
  var count = 0
  while count < 3 {
    count += 1
  }
  assert count == 3
  var seen: List[UInt64] = []
  for value: UInt64 in 1..=5 {
    if value == 2 { continue }
    if value == 5 { break }
    seen.push(value)
  }
  assert seen == [1, 3, 4]
}
```

### Integer overflow

The compiler proves that no integer operation overflows, divides by zero, or
shifts past the type's bit width. An unbounded `left + right` on `UInt8` fails:

```text
root.strat:2:3: error[prover.overflow]: `left + right` may overflow `UInt8`. It can also be checked first with an `if`, or done with the checked operation.
  |   left + right
  |   ^^^^^^^^^^^^

1 error
```

Choose the contract or operation that fits the caller's needs:

```strat
import standard.numbers.integers

fun add_in_range(left: UInt8, right: UInt8) -> UInt8
  requires left + right <= UInt8.maximum
{
  left + right
}

fun add_checked(left: UInt8, right: UInt8) -> Option[UInt8] {
  integers.checked_add(left, right)
}

fun add_clamped(left: UInt8, right: UInt8) -> UInt8 {
  integers.saturating_add(left, right)
}

fun add_or_panic(left: UInt8, right: UInt8) -> UInt8
  can panic unless left + right <= UInt8.maximum
{
  left + right
}

test "overflow handling" {
  assert add_in_range(100, 155) == 255
  assert add_checked(200, 55) == Some(255)
  assert add_clamped(200, 100) == 255
  assert add_or_panic(100, 155) == 255
}
```

- Use `requires` when the caller must guarantee the bound, `checked_*` or an
  `if` guard when failure is part of the result, `can panic unless <bound>`
  when crashing is appropriate (callers proving the bound need no `panic`), and
  `saturating_*`/`wrapping_*` when clamping or modular arithmetic is intended.
- **Arithmetic in contracts is exact** (`Integer`), so `left + right <= UInt8.maximum`
  cannot itself overflow.

## 2. Types, Invariants, and Pattern Matching

### Records and tuples

- **Records** have named fields. Construct a record by labeling every field in
  any order (`Rectangle(width: 30, height: 50)`); field expressions evaluate in
  source order. A bare variable matching a field name is shorthand for
  `name: name` (`Rectangle(width, height)`), and single-field records
  (newtypes) may omit the label (`UserId(7)`).
- **Updating and destructuring:** `with` replaces one or more fields.
  `frame with (width: 60)` produces a copy with the new width.
  For a nested record, nest `with`
  (`mark with (point: mark.point with (x: 4))`). The base evaluates once before
  the replacement expressions, which evaluate in source order. The pattern
  `val (width, height) = frame` destructures a record by field name.
- **Type constants and defaults:** a type can own named constants such as
  `Config.quiet`, or a conventional `default()` constructor (combine with
  `with`, as in `Config.default() with (verbose: true)`).
- **Tuples** group values by position. A pair such as `(2, true)` has
  type `(Int64, Bool)`. Tuple patterns require parentheses:
  `val (number, flag) = pair` binds the components in order, and `_` discards a
  component.

```strat
type Rectangle(width: UInt32, height: UInt32)
type Config(retries: UInt64, verbose: Bool)
type UserId(number: UInt64)

val Config.quiet: Config = Config(retries: 0, verbose: false)

test "records and tuples" {
  val frame = Rectangle(width: 30, height: 50)
  assert (frame with (width: 60)) == Rectangle(height: 50, width: 60)
  assert Config.quiet.retries == 0 && UserId(7) == UserId(number: 7)
  val (x, flag) = (2, true)
  assert x == 2 && flag
}
```

### Methods

Methods are named `Type.method` in the type's module. A method taking `self`
(read-only), `ref self` (in-place mutation), or `move self` (takes ownership) is
called with dot syntax (`frame.area()`, `frame.rotate()`) or qualified
(`Rectangle.area(frame)`). A method without `self` is an associated function
such as `Rectangle.square(10)`. Methods and member constants share one
namespace on their type.

```strat
import standard.numbers.integers

type Rectangle(width: UInt32, height: UInt32)

fun Rectangle.square(size: UInt32) -> Rectangle {
  Rectangle(width: size, height: size)
}

fun Rectangle.area(self) -> UInt64 {
  val width: UInt64 = integers.from_integer(self.width)
  val height: UInt64 = integers.from_integer(self.height)
  width * height
}

fun Rectangle.rotate(ref self) {
  val width = self.width
  self.width = self.height
  self.height = width
}

test "methods" {
  var frame = Rectangle(width: 30, height: 50)
  assert frame.area() == 1500
  frame.rotate()
  assert frame.width == 50 && Rectangle.square(10).area() == 100
}
```

### Sum types, `Option`, and `Result`

Sum types list variants separated by `|`. Variants are qualified in expressions
(`Expression.Number`) and unqualified in patterns (`Number(value)`), where
fields match by name (`Move(x: column, ..)` renames `x`). Mark recursive
variants `indirect` to heap-allocate their fields.

A fieldless variant omits parentheses in its declaration, construction, and
patterns. For `type Signal = Stop | Go`, construct `Signal.Stop` and match
`Stop`. Empty records keep their parentheses.

The prelude defines `Option[Value]` (`Some(value)` / `None`) and
`Result[Value, Error]` (`Ok(value)` / `Err(error)`), whose variants are written
unqualified. Postfix `?` unwraps `Some`/`Ok` or returns `None`/`Err` early from
the enclosing function:

```strat
import standard.numbers.integers

type Expression =
  | Number(value: Int64)
  | indirect Sum(left: Expression, right: Expression)
  | indirect Product(left: Expression, right: Expression)

fun Expression.evaluate(self) -> Option[Int64] {
  match self {
    Number(value) => Some(value)
    Sum(left, right) => integers.checked_add(left.evaluate()?, right.evaluate()?)
    Product(left, right) => integers.checked_multiply(left.evaluate()?, right.evaluate()?)
  }
}

test "sum types and Option" {
  val tree = Expression.Sum(
    left: Expression.Number(2),
    right: Expression.Product(left: Expression.Number(3), right: Expression.Number(4)),
  )
  assert tree.evaluate() == Some(14)
  assert UInt16.parse("8080").ok() == Some(8080)
  assert UInt16.parse("bad").ok().unwrap_or(80) == 80
}
```

### Pattern matching

| Pattern | Matches |
|---|---|
| `_` | Anything, binds nothing |
| `name` | Anything, binds `name` (bare names *always* bind variables, never constants) |
| `200`, `true`, `"text"` | That literal |
| `400..=499` | Inclusive integer or character range |
| `301 \| 302` | Either pattern (both branches must bind the same names, with the same types, and with the same modes unless the type is `Plain`) |
| `Some(v)`, `Move(x, y)` | Variant, binding fields by name (`Move(x: col, ..)` renames / skips) |
| `Move as movement` | The whole `Move` variant, binding `movement` with its variant type |
| `(x, y)` | Record fields by name or tuple elements by position |
| `http.ok`, `Config.quiet` | Constant, qualified by its module or type |
| `pattern if cond` | Pattern when guard holds |

- `match left, right` matches multiple scrutinees per arm. Every `match` must
  be exhaustive; unreachable arms warn.
- `value is pattern` evaluates to `Bool`, bringing pattern bindings into scope
  on the right of `&&` and `==>`, and inside the `if` or `while` body.
- `val pattern = value else { ... }` binds for the enclosing block; the `else`
  block must diverge (`return`, `break`, `continue`, or crash).
- Plain `val`, `var`, `for`, and lambda parameters require irrefutable patterns.

```strat
import standard.numbers.integers

fun classify(left: Int64, right: Int64) -> String {
  match left, right {
    0, 0 => "both zero"
    0, _ => "one zero"
    _, 0 => "one zero"
    x, y if x == y => "equal"
    _, _ => "different"
  }
}

fun first_long_word(words: List[String]) -> Option[UInt64] {
  if words.get(0) is Some(word) && word.length() > 3 {
    return Some(word.length())
  }
  None
}

fun double_first(numbers: List[Int64]) -> Option[Int64] {
  val Some(first) = numbers.get(0) else {
    return None
  }
  integers.checked_multiply(first, 2)
}

test "patterns, is, and let else" {
  assert classify(0, 4) == "one zero"
  assert classify(3, 3) == "equal"
  assert first_long_word(["strat", "go"]) == Some(5)
  assert double_first([21]) == Some(42) && double_first([]) == None
}
```

### Type invariants

A type's `invariant` is proven at construction, after each assignment, and when
a mutable borrow ends, and is assumed on every received value. To update
related fields together, use a `with` expression or a call taking multiple
`ref` arguments so the invariant is checked once on the combined result.

```strat
type Span(start: UInt64, end: UInt64)
  invariant start <= end

type Percent(value: UInt8)
  invariant value <= 100

fun Percent.new(value: UInt8) -> Option[Percent] {
  if value <= 100 { Some(Percent(value)) } else { None }
}

fun Percent.complement(self) -> Percent {
  Percent(100 - self.value)
}

fun width(span: Span) -> UInt64 {
  val (start: low, end: high) = span
  high - low
}

test "type invariants" {
  assert width(Span(start: 2, end: 7)) == 5
  assert Percent.new(30).map(fun(p) { p.complement().value }) == Some(70)
  assert Percent.new(130).is_none()
}
```

### Variant types and variant unions

Each variant of a sum also declares its own type (such as `Message.Move` or
`Option.Some[Int64]`), inheriting the sum's visibility, generic parameters, and
runtime layout. Each variant inherits the sum's invariants.

To constrain a single variant, write an implication invariant on the sum type:

```strat
type Reading =
  | Percent(value: UInt8)
  | Missing
  invariant self is Percent(value) ==> value <= 100
```

The invariant applies whether constructing `Reading` or `Reading.Percent`.

Inside a type definition or method, `Self` names the enclosing type with its
type arguments (so `Self.Move` refers to `Message.Move` in types and constructs
a variant in expressions). All variants share the sum's method namespace, and
methods may annotate `self` (placing any mode before `self`, as in
`ref self: Self.Move` or `move self: Self.Move | Self.Stop`) to restrict the
receiver to a variant, variant union, or refinement. Qualified calls use the
sum's name (`Message.at_origin(movement)`).

- **Widening and narrowing:** a variant widens freely to its sum type (except
  for `ref` parameters, which require the exact type). An `is` test, `match`
  arm, or assertion narrows an immutable place (`val`, read/`move` parameter, or
  field path); bind a `var` with `val` or match it directly. When only a proof
  establishes the variant, narrow it with `val Move(..) = message else { unreachable }`.
- **Variant unions:** `Message.Move | Message.Stop` accepts any of the listed
  variants; a `match` on a union needs to cover only those variants.
- **Binding a variant:** `Move as movement` binds the whole value as
  `Message.Move` and works inside nested patterns or before guards.

```strat
type Message =
  | Move(x: Int64, y: Int64)
  | Stop
  | Pause

fun Message.at_origin(self: Self.Move) -> Bool {
  self.x == 0 && self.y == 0
}

fun coordinate(message: Message.Move) -> Int64 {
  message.x
}

fun read_x(message: Message.Move | Message.Stop) -> Int64 {
  if message is Stop { return 0 }
  coordinate(message)
}

fun should_stop(message: Message) -> Bool {
  match message {
    Move as movement => movement.at_origin()
    Stop | Pause => true
  }
}

test "variant types and unions" {
  val step = Message.Move(x: 4, y: 0)
  assert read_x(step) == 4 && read_x(Message.Stop) == 0
  assert should_stop(Message.Move(x: 0, y: 0)) && !should_stop(step)
}
```

### Named refinements

`type T: U` defines a named refinement of `U` with additional `invariant`
clauses (or names a variant union when no invariant is added). A refinement
shares `U`'s runtime layout, inherits all invariants of its base, and widens
freely to `U`. Passing a base value where a refinement is expected requires a
proof of the refinement's invariants—established by an `if` guard, early return,
or contract—while `ref` parameters require the exact refined type.

Named refinements share the method namespace of their underlying carrier type
(the type reached after widening through all refinements and variants). Any
module may define a refinement, while methods belong to the carrier's module
and restrict the receiver (`fun Base.read(self: Child)`, callable as
`value.read()` or `Base.read(value)`). Methods cannot be overloaded across
refinements of the same carrier.

```strat
type Positive: Int64
  invariant self > 0

type NonEmpty[T]: List[T]
  invariant !self.is_empty()

fun first(items: NonEmpty[Int64]) -> Int64 {
  items[0]
}

fun first_or_zero(items: List[Int64]) -> Int64 {
  if items.is_empty() { return 0 }
  first(items)
}

fun double_positive(value: Positive) -> Int64
  requires value <= Int64.maximum / 2
{
  value * 2
}

test "named refinements" {
  assert first_or_zero([9, 4]) == 9 && first_or_zero([]) == 0
  val positive: Positive = 7
  assert double_positive(positive) == 14
}
```

## 3. Ownership and Views

Every variable owns its value, and no two names alias a mutable value. Values
are freed when their owner goes out of scope. There is no garbage collector, no
stored references, and no lifetime annotations.

### Parameter modes

A parameter takes a read-only view, an exclusive borrow, or ownership.
Write the mode when passing a place to an ordinary parameter.

| Parameter | Call site | Semantics |
|---|---|---|
| `items: List[Int64]` | `has_negative(items)` | Read-only view, zero copy |
| `items: ref List[Int64]` | `reset(ref items)` | Exclusive in-place mutation |
| `item: move String` | `keep(move item)` | Takes ownership from caller |

A read-only `List` parameter accepts a `List`, literal, or slice
(`numbers[1..]`, or `array[..]` for an `Array`). A `ref` parameter
accepts a slice (`ref numbers[1..]`, `ref array[..]`) when the function's
contract guarantees its length does not change.

A method declaration specifies the mode of `self`. The compiler infers the
receiver mode at each call. Write `config.servers.sort()` or
`List.sort(config.servers)` for a method declared with `ref self`. Both
forms require mutable storage. An explicit mode on the receiver is an error.

```strat
fun has_negative(numbers: List[Int64]) -> Bool {
  for number in numbers {
    if number < 0 {
      return true
    }
  }
  false
}

fun reset(numbers: ref List[Int64]) {
  for number in ref numbers {
    number = 0
  }
}

test "parameter modes" {
  var numbers = [3, -4, 5]
  assert has_negative(numbers) && !has_negative(numbers[2..])
  reset(ref numbers)
  assert numbers == [0, 0, 0]
}
```

### Copying and moving

The compiler infers copying from a type's runtime fields. A generic function
can require `Plain` or `Copyable` when it needs to copy a value.

- **`Plain`** values copy implicitly. Numbers, `Bool`, and `Character` are
  `Plain`. Tuples, records, and inline sums can be `Plain` when all their
  runtime fields are `Plain`.
- **`Copyable`** includes `Plain` types, `String`, and collections of `Copyable`
  elements. Arrays are never `Plain`. If the element type is `Copyable`,
  `copy(array)` makes an independent copy.
- **Non-`Copyable`** values include unique resources such as open file handles.

`copy` is a generic prelude function. Its parameter type must satisfy
`Copyable`. Write `copy(item.name)` to copy the field or `copy(item).name`
to copy the record first.

Storing a value in a `var`, an `move` parameter, a record field, a collection
element, or a return value requires ownership. A temporary such as a literal
or call result already provides an owned value, and a field of a fresh owned
record transfers directly. For a non-`Plain` place (a variable, field, or
element), write `move` to move the value or `copy` to copy it.

```strat
fun collect_names(first: move String, second: move String) -> List[String] {
  var names: List[String] = []
  names.push(move first)
  names.push(move second)
  names
}

test "copy and move" {
  var first: List[Int64] = [1, 2]
  var second = copy(first)
  second.push(3)
  assert first == [1, 2] && second == [1, 2, 3]
  assert collect_names("Ada", "Grace") == ["Ada", "Grace"]
}
```

### Views and mutable borrows

Reading a `Plain` value copies it, so reading an integer out of a list leaves
the list free to mutate. Reading an array, a heap-owning value, or a slice
borrows its storage as a *view*. Write `view T` when returning
a view from a function or storing one in a record field or `var`
(`view List[Int64]`, `view String`).

A composite value can hold both owned data and views; copying it clones the
owned fields while keeping each view bound to its original owner.

Two rules prevent use-after-free and dangling views:

1. **While a view is live (until its last use), its owner cannot be mutated or
   moved.**
2. **A view cannot outlive its owner.** A function can return a view only of
   values viewed by its parameters.

A `val` or `var` viewing a temporary (`val middle = make_list()[1..4]`) extends
the temporary's lifetime to the end of the block.

```strat
fun tail(items: List[Int64]) -> view List[Int64]
  requires items.length() > 0
{
  items[1..]
}

fun first_name(names: List[String]) -> Option[String] {
  match names.get(0) {
    Some(name) => Some(copy(name))
    None => None
  }
}

test "views" {
  val items = [1, 2, 3, 4]
  assert items[1..3] == [2, 3]
  assert tail(items) == [2, 3, 4]
  assert first_name(["Ada", "Grace"]) == Some("Ada")
}
```

#### Returning mutable borrows

Methods that expose mutable access to a part return a *mutable borrow* `ref T`
or a wrapper such as `Option[ref T]` (for example, `Map.get_mut` or
`Map.get_or_insert`).

- **Using a mutable borrow:** mutate the result directly or bind it with `val`
  (such as `val Some(entry) = map.get_mut(key) else { return }`). The
  borrowed owner cannot be read, mutated, or moved until the borrow's last use.
- **Restrictions:** a mutable borrow cannot be stored in a `var`, collection,
  or `ref` parameter, and cannot escape its owner. A mutable borrow of a slice
  permits element changes without changing its length. Disjoint record fields
  and non-overlapping slices (such as `ref items[0..mid]` and
  `ref items[mid..]`) can be borrowed mutably at the same time when the prover
  establishes disjointness.
- **Narrowing borrow sources (`views`):** by default, a returned view or
  mutable borrow borrows every eligible input. Add `views self`,
  `views self.field`, `views in source`, or `views nothing` to restrict what
  the result may borrow, leaving other inputs free to mutate.

```strat
type Item(name: String, count: UInt64)
type Shelf(items: List[Item])

fun Shelf.first_item(ref self) -> ref Item
  requires self.items.length() > 0
  ensures self.items.length() == old(self.items.length())
{
  ref self.items[0]
}

test "returning a mutable borrow" {
  var shelf = Shelf(items: [Item(name: "pen", count: 1)])
  val item = shelf.first_item()
  item.count = 5
  assert shelf.items[0].count == 5
}
```

### Moving out of places, `match move`, and `match ref`

You may move a field out of a value or move out of a `ref` parameter with `move`,
provided it is reinitialized before use or return (`Option.take` uses this).

Patterns bind views of the scrutinee's fields by default. Write `match move`,
`if move x is ...`, or `val move ... else` to move fields out of an owned
scrutinee, and `match ref` to bind mutable borrows to matched fields in place:

```strat
type Entry =
  | Empty
  | Named(name: String, count: UInt64)

fun into_name(entry: move Entry) -> Option[String] {
  match move entry {
    Empty => None
    Named(name, ..) => Some(move name)
  }
}

fun increment_count(entry: ref Entry)
  can panic
{
  match ref entry {
    Empty => {}
    Named(count, ..) => count += 1
  }
}

test "moving out of places and scrutinees" can panic {
  var slot = Some("draft")
  assert slot.take() == Some("draft") && slot == None
  var named = Entry.Named(name: "Ada", count: 1)
  increment_count(ref named)
  assert named == Entry.Named(name: "Ada", count: 2)
  assert into_name(move named) == Some("Ada")
  assert into_name(Entry.Empty) == None
}
```

## 4. Collections

### Lists

`List[Element]` is a growable heap sequence. Empty literals require a type
annotation (`var names: List[String] = []`). Indexing (`numbers[1]`) and slices
(`numbers[1..3]`, `numbers[..2]`, `numbers[1..]`) are proven in bounds, or
panic out of bounds in code that declares `can panic`; `get` returns `Option`.

| Loop form | Behavior |
|---|---|
| `for item in items` | Read-only view per element |
| `for item in ref items` | In-place `ref` element (cannot change length) |
| `for item in move items` | Moves elements out of the list |
| `for item in make_items()` | Evaluates the call once and reads each element as in `for item in items` |
| `for item in move make_items()` | Moves elements out of the returned list |
| `for (index, item) in items.enumerate()` | Tuple of index and view |
| `for item in items.reversed()` | Reverse order |

A temporary list lives until the loop exits, and a view into its storage cannot
escape the loop. Use `for item in move (source.items())` to consume the result of a method call.

A transformation that can reuse its input storage should take `move self`.
For example, `sorted` and `sorted_unique` consume the list and allocate
nothing. Chain them directly on a temporary, as in
`names.map(fun(name) { name.length() }).sorted()`. Use `numbers.sorted()`
to consume a named list, `copy(numbers).sorted()` to preserve the original,
or `numbers.sort()` to sort in place.

`List` provides `map`, `filter`, `filter_map`, `flat_map`, `fold`, `find`,
`any`, and `all`. A callback passed to `map`/`filter` knows only that its
argument is an element of the collection (unless caller `requires` bounds
every element).

`filter` consumes the list and retains elements in order. Only the predicate
can allocate. Use `items.retain(predicate)` to update a binding. To keep
the input and copy only matching elements, use
`items.filter_map(fun(item) { if predicate(item) { Some(copy(item)) } else { None } })`.

```strat
fun longest(names: move List[String]) -> Option[String] {
  var best: Option[String] = None
  for name in move names {
    match best {
      None => best = Some(move name)
      Some(current) => {
        if name.length() > current.length() {
          best = Some(move name)
        }
      }
    }
  }
  best
}

test "lists" {
  var numbers = [5, 3, 8]
  numbers.push(1)
  numbers.insert_at(0, item: 9)
  assert numbers.remove_at(1) == 5 && numbers.pop() == 1
  assert copy(numbers).sorted() == [3, 8, 9] && numbers[1..] == [3, 8]
  assert numbers.filter(fun(n) { n % 2 == 0 }) == [8]
  assert ["1", "x", "3"].filter_map(fun(t) { Int64.parse(t).ok() }) == [1, 3]
  val longest_word: UInt64 = ["ab", "cde"].fold(0, fun(acc, w) {
    if w.length() > acc { w.length() } else { acc }
  })
  assert longest_word == 3
  assert longest(["Ada", "Grace", "Alan"]) == Some("Grace") && longest([]) == None
}
```

### Strings

`String` is growable UTF-8 text. Slices such as `trim()` or `split()` return
`view String` (comparable directly with `String`; `copy` allocates a new
`String`).

- **String literals are static constants:** `val name = "Ada"` binds a view
  (zero allocation) and cannot be moved with `move`; pass `"Ada"` directly or
  `copy(name)` where an owned `String` is needed, or bind with `var`.
- **No `+` operator and no indexing:** build text with `"${...}"` interpolation
  or `text.push(...)` / `push_character`. `length()` is byte length; use
  `bytes()`, `characters()`, `graphemes()`, and `character_count()` for text
  units.
- **Escapes and raw strings:** `\n`, `\t`, `\r`, `\0`, `\\`, `\"`, `\${`,
  `\u{e9}`. Triple-quoted `"""..."""` raw strings ignore escapes and strip
  common leading indentation when multiline. Prefix a raw string with one or
  more `$` signs (`$"""..."""`, `$$"""..."""`) to enable interpolation only
  with the matching number of `$` signs (`$${expr}`), leaving single `$`
  characters literal.
- **Parsing:** numeric types provide `parse` returning `Result`.

```strat
test "strings" {
  var text = "apples: "
  text.push("${3}")
  text.push_character(Character"!")
  assert text == "apples: 3!"
  val poem = """
    roses are red
    violets are blue
    """
  assert poem.lines().length() == 2 && """C:\path\to""".length() == 10
  assert "a,b,c".split(",").length() == 3 && "  hi  ".trim() == "hi"
  assert "naïve".length() == 6 && "naïve".character_count() == 5
  assert Int64.parse("-42") == Ok(-42) && UInt8.parse("300").is_err()
}
```

#### Tagged templates

Prefixing a string literal with a type (`Tag"..."`) validates the literal at
compile time and constructs a `Tag` value (usable in constants as well).
Standard tags include `regex.Regex`, `html.Html` (auto-escaping
interpolations), `url.Url`, `json.Value`, `files.Glob`, `processes.Command`,
`http.Route`, `time.Layout`, `Character`, and `UInt8`. Custom tag types define
`is_valid_template` and `from_template` (whose parameter fixes the
interpolation type). Interpolated expressions follow normal ownership rules for
the tag's interpolation type (for example, `${move name}` or `${copy(name)}` for
owned `String` values, or `${name}` for `view String`).

```strat
import standard.html
import standard.regex

fun greeting_page(name: String) -> html.Html {
  html.Html"<p>Hello, ${html.text(name)}</p>"
}

test "tagged templates" {
  val word = regex.Regex"[a-z]+"
  assert word.is_full_match("strat") && !word.is_full_match("Strat")
  assert greeting_page("<script>").text() == "<p>Hello, &lt;script&gt;</p>"
}
```

### Maps, sets, and `standard.collections`

`Map[Key, Value]` and `Set[Element]` preserve insertion order and require
`Comparable` on keys and elements.

- **Map literals and indexing:** `[:]` is an empty map; `["http": 80]` is a
  non-empty map. `ports[key] = value` inserts or replaces, `ports[key]`
  requires proof of membership, and `get` returns `Option[view Value]`.
- **In-place updates:** `get_mut` returns `Option[ref Value]`, `get_or_insert`
  returns `ref Value`, and `update` mutates an entry through a callback.
- **Iteration** over a `Map` or `SortedMap` yields `(Key, Value)` pairs:
  `for (key, value) in map` (or `map.entries()` on a `Map`) borrows entries,
  `for (key, value) in move map` consumes them, and `keys()` or `values()`
  iterates one side.
- **Sets and other collections:** set literals use `[1, 2]` when a `Set` type
  is expected. `Map` and `Set` do not implement `Comparable`;
  compare two `Map`s with `has_equal_entries` and two `Set`s with
  `has_same_elements`. `standard.collections` also provides `Deque`, `Heap`,
  `SortedMap`, `SortedSet`, `BitSet`, and `LruCache`. Compare the elements of
  two `Deque`s with `has_same_elements`, and those of two `Heap`s through
  `to_sorted_list`, not with `==`.

```strat
import standard.collections

fun count_words(text: String) -> Map[String, UInt64]
  can panic
{
  var counts: Map[String, UInt64] = [:]
  for word in text.split_whitespace() {
    counts.update(copy(word), default: 0, change: fun(count) { count += 1 })
  }
  counts
}

fun group_by_lowercase(words: List[String]) -> Map[String, List[String]] {
  var groups: Map[String, List[String]] = [:]
  for word in words {
    val key = word.to_lowercase()
    groups.get_or_insert(move key, default: []).push(copy(word))
  }
  groups
}

test "maps, sets, and deque" can panic {
  assert count_words("the cat saw the dog").get("the") == Some(2)
  assert group_by_lowercase(["Ab", "ab"]).get("ab") == Some(["Ab", "ab"])
  var seen: Set[Int64] = [1, 2]
  seen.insert(3)
  seen.remove(1)
  assert seen.contains(3) && seen.length() == 2
  var queue: collections.Deque[String] = []
  queue.push_back("b")
  queue.push_front("a")
  assert queue.pop_front() == Some("a")
}
```

## 5. Contracts and Termination

`strat check` proves contracts with Z3 in isolation: **a caller knows a callee
only by its signature, never its body.** Editing a function body never breaks
callers as long as its signature holds.

### Preconditions, postconditions, and `modifies`

- `requires P`: precondition proven at every call site.
- `ensures Q`: postcondition proven at every return; `result` names the return
  value, and `old(expr)` names an expression's entry value. For a function
  returning a mutable borrow, `result` is the initial value of the borrowed
  place, `final(result)` is its value when the borrow ends, and `self` is the
  owner's state after the borrow ends.
- `modifies`: lists the places a function may change through `ref` parameters
  (multiple `modifies` clauses combine). Without `modifies`, a function may
  change any part of every `ref` parameter. A field path such as `self.count`
  restricts mutation to that field and its contents, and `buffer[..]` permits
  changing elements without changing length. Callers can keep views of unlisted
  places live across the call and rely on their entry values in proofs. Listed
  places must be disjoint.

State what callers need in `ensures` rather than mirroring the body.

```strat
fun double(value: Int64) -> Int64
  requires Int64.minimum <= value * 2 && value * 2 <= Int64.maximum
  ensures result == value * 2
{
  value * 2
}

fun quadruple(value: Int64) -> Int64
  requires Int64.minimum <= value * 4 && value * 4 <= Int64.maximum
  ensures result == value * 4
{
  double(double(value))
}

type Tally(count: UInt64, limit: UInt64)

fun Tally.increment(ref self)
  modifies self.count
  requires self.count < self.limit
  ensures self.count == old(self.count) + 1
{
  self.count += 1
}

fun add_two_to(tally: ref Tally)
  requires tally.count + 2 <= tally.limit
  ensures tally.count == old(tally.count) + 2
{
  tally.increment()
  tally.increment()
}

test "contracts and modifies" {
  assert quadruple(3) == 12
  var tally = Tally(count: 1, limit: 5)
  add_two_to(ref tally)
  assert tally.count == 3
}
```

### Loop invariants

Across loop iterations, the prover retains only what the loop's `invariant`
clauses state (checked on entry, preserved by each iteration, and available
after exit). In a range loop's clauses, the loop variable is the next index
(`0` on entry, `limit` on exit). In any `for` loop's clauses, `visited` is the
`Sequence` of elements or indexes already processed.

```strat
fun sum_below(limit: UInt64) -> UInt64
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

fun all_positive(numbers: List[Int64]) -> Bool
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

test "loop invariants" {
  assert sum_below(4) == 6
  assert all_positive([1, 2]) && !all_positive([1, -2])
}
```

### Termination

**Every function terminates unless it declares `can run_forever`.** Functions
using `run_forever` cannot declare a `time` cost and cannot be called in
specifications.

Loops must decrease a measure on every iteration, and recursion is checked by
size-change termination (every recursive cycle—including calls in `proof`
blocks and `assert` conditions—must strictly decrease at least one measure
without growing it elsewhere in the cycle). Each function chooses its measures
independently, even in mutual recursion:

| Construct | Termination measure |
|---|---|
| `for` loop | Remaining elements |
| `while` loop starting with `<`, `<=`, `>`, `>=` | Distance between the two sides |
| Recursive function without `decreases` | Structural sizes of parameters/parts (fields, elements, map values, shorter slices) and fixed-width integer parameters |
| Explicit `decreases m, n` | Non-negative integers or inductive values, compared lexicographically (replaces inferred measures) |
| `decreases m unless run_forever in E` | `m` when `E` excludes `run_forever`; requires `E` (or `run_forever`) |

```strat
fun gcd(first: UInt64, second: UInt64) -> UInt64
  decreases second
{
  if second == 0 { first } else { gcd(second, first % second) }
}

fun first_power_of_two_above(limit: UInt64) -> UInt64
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

fun count_popped(items: move List[UInt64]) -> UInt64
  ensures result == old(items.length())
{
  var remaining = move items
  var count: UInt64 = 0
  while remaining.try_pop() is Some(_)
    invariant count + remaining.length() == old(items.length())
    decreases remaining.length()
  {
    count += 1
  }
  count
}

test "termination" {
  assert gcd(12, 18) == 6
  assert first_power_of_two_above(5) == 8
  assert count_popped([2, 3, 5]) == 3
}
```

Without `invariant power >= 1`, `while power <= limit` fails termination
checking because `power` could be `0`.

## 6. Error Handling, Capabilities, and Testing

### Recoverable errors with `Result`

Recoverable failures return `Result[Value, Error]`, typically with a custom sum
type for `Error`:

```strat
type SettingError =
  | MissingEquals(line: String)
  | BadNumber(name: String, text: String)

type Setting(name: String, value: UInt64)

fun parse_setting(line: String) -> Result[Setting, SettingError] {
  val parts = line.split_at_most("=", parts: 2)
  if parts.length() != 2 {
    return Err(SettingError.MissingEquals(copy(line)))
  }
  val name = parts[0].trim()
  val text = parts[1].trim()
  val value = UInt64.parse(text).map_error(fun(_) {
    SettingError.BadNumber(name: copy(name), text: copy(text))
  })?
  Ok(Setting(name: copy(name), value))
}

test "Result and ?" {
  assert parse_setting("retries = 3") == Ok(Setting(name: "retries", value: 3))
  assert parse_setting("retries") == Err(SettingError.MissingEquals("retries"))
  assert parse_setting("retries = nope") == Err(SettingError.BadNumber(name: "retries", text: "nope"))
}
```

`?` returns an `Err` unchanged with no implicit error conversion. Convert
errors explicitly with `map_error`, or convert `Option` to `Result` with
`option.ok_or(error)`. Key combinators: `map`, `map_error`, `and_then`,
`unwrap_or`, `ok`, `is_ok`, `is_err`.

### Unrecoverable errors with `panic`

`unreachable` is a proof obligation: the facts on its path must prove it cannot
execute.

`panic` is a capability: code can crash only if its signature declares
`can panic`. Panics cannot be caught and exit with status 101 plus a stack
trace.

- `option.expect(message)` / `result.expect(message)` declare
  `can panic unless self is Some(_)` / `Ok(_)`: callers that prove presence
  need no `panic`. Standard checked operations (`List.remove_at`,
  `Duration.seconds`) use the same pattern.
- `panic(message)` diverges, so subsequent code may rely on the guarded
  condition being false.
- In a function with `can panic`, overflow, division by zero, out-of-range
  shifts, out-of-bounds indexing or slicing, and missing map keys panic at
  runtime instead of requiring a proof. Loop iteration and specification
  expressions remain proven.
- Functions without `can panic` are proved free of these failures, so the
  compiler elides their runtime checks (likewise for callers that prove the
  guard of `can panic unless <bound>`). Passing `--skip-proofs` assumes every
  proof holds; running unproved code whose assumptions fail has undefined
  behavior.

```strat
fun largest(items: List[Int64]) -> Int64
  can panic
{
  items.maximum().expect("the list holds at least one item")
}

fun average(total: UInt64, count: UInt64) -> UInt64
  can panic
{
  if count == 0 {
    panic("average requires at least one sample")
  }
  total / count
}

test "panic helpers" can panic {
  assert largest([10, 30, 20]) == 30
  assert average(20, count: 4) == 5
}
```

### Capabilities and `provide`

A capability names an operation, such as `time.now`, or a marker without an
operation, such as `run_forever`. A function declares the capabilities it needs
with one or more `can` clauses (where `unless` applies only to the preceding
capability), and every caller must supply them up to `main`. Calling a
capability operation uses ordinary call syntax (`time.now()`). `main` receives
real runtime implementations for its declared capabilities.

A *capability set* such as `files.Read` abbreviates a list of capabilities and
is interchangeable with listing its members. Only `panic` and `run_forever` are
always in scope; import the module of any other capability as for a function.

| Capability | Purpose | Test fake |
|---|---|---|
| `console.Write`, `console.Read`, `console.terminal` | Standard output and error, input, terminal | `console.CapturedConsole` |
| `files.Read`, `files.Write` | Reading and listing, writing files | `files.MemoryFiles` |
| `streams.Transfer`, `streams.Children` | Byte I/O and close, child control | `simulation.World` |
| `streams.Handles` | All open handle operations | `files.MemoryFiles` (for files) |
| `network.Client`, `network.Server` | Outgoing/incoming network | `simulation.World` |
| `time.Read`, `time.sleep` | Wall/monotonic time, sleeping | `time.FixedClock`, `time.ManualClock` |
| `random.next` | OS randomness | `random.SeededRandom` |
| `environment.Read` | Env vars, cwd, platform | `environment.FixedEnvironment` |
| `system.Telemetry` | Host counters and OS information | `system.Snapshot` |
| `files.Volumes` | Mounts, volume capacity, quotas and devices | `files.MemoryFiles` with a `files.VolumeTable` |
| `network.interfaces` | Interface addresses, flags and byte counters | `network.FixedInterfaces` or `simulation.World` |
| `processes.Run`, `processes.pipeline`, `processes.configure_child` | Subprocesses and child settings | `simulation.World` |
| `processes.Inspect`, `processes.send_signal`, `processes.wait_signal` | Process inspection and signals | `simulation.World` |
| `processes.limit`, `processes.set_limit` | Current process resource limits | `simulation.World` |
| `terminals.open`, `terminals.spawn` | Terminal pairs and interactive processes | `simulation.World` |
| `terminals.Query`, `terminals.Configure` | Terminal queries, attribute and device controls | `simulation.World` |
| `tasks.Run` | `concurrent` tasks | `tasks.SeededTasks` |
| `main_thread.Hold` | Pinning a task to the main thread | `tasks.SeededTasks` |
| `panic` | Crashing the process | None (uncatchable) |
| `run_forever` | Unproven termination | None |

`time.Clock` combines `time.Read` and `time.sleep`. `files.All` combines
`files.Read` and `files.Write`. `network.All` combines `network.Client` and
`network.Server`. `processes.All` combines `processes.Run` and
`processes.wait_signal`. Grant volume queries, interface enumeration,
process inspection, replacement, configuration and signaling by PID
separately. Prefer individual capabilities where possible. For example,
`processes.arguments` can expose secrets in other programs’ command lines.
`simulation.World` deterministically simulates files, networking, processes,
and clocks from a seed.

Tests and callers supply implementations with `provide`:

```strat
import standard.console
import standard.files
import standard.time

fun archive(name: String) -> Result[UInt64, SystemError]
  can files.read_text, files.write_text, console.print_line
{
  val text = files.read_text(files.Path.new(name))?
  files.write_text(files.Path.new("${name}.bak"), contents: text)?
  console.print_line("archived ${name}")
  Ok(text.length())
}

fun stamp(message: String) -> String
  can time.now
{
  "${time.now().unix_seconds()} ${message}"
}

test "providing fakes" {
  var disk = files.MemoryFiles.new().with_text(files.Path.new("notes.txt"), contents: "hello")
  var screen = console.CapturedConsole.new(input: [])
  val size = provide files.All from ref disk, console.All from ref screen {
    archive("notes.txt")
  }
  assert size == Ok(5)
  assert disk.text(files.Path.new("notes.txt.bak")) == Some("hello")
  assert screen.captured_output() == "archived notes.txt\n"
  val clock = time.FixedClock(time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000))
  assert (provide time.Clock from clock { stamp("started") }) == "1700000000 started"
}
```

A `provide` block holds each implementation for its scope—borrowing for
reading, borrowing exclusively with `ref`, or taking ownership with `move`.
Provide multiple sets from one value with a parenthesized list such as
`(files.All, streams.Handles) from ref disk`, and separate distinct
implementations with commas. An inner `provide` of one operation leaves the
rest of an outer set in place. The enclosing scope of `provide` supplies any
capabilities the implementing methods declare.

### Handles

A *handle* represents an OS resource (such as `FileReader` from
`files.open_read`) and requires `streams.Handles` to operate on. Handles are not
`Copyable` and are closed automatically on every exit path (closing never
fails):

```strat
import standard.files
import standard.streams

fun count_lines(name: String) -> Result[UInt64, SystemError]
  can files.open_read, streams.Handles, panic, run_forever
{
  var reader = files.open_read(files.Path.new(name))?
  var count: UInt64 = 0
  while reader.read_line()? is Some(_) {
    count += 1
  }
  Ok(count)
}

test "file handle" can panic, run_forever {
  var disk = files.MemoryFiles.new().with_text(files.Path.new("a.txt"), contents: "one\ntwo\n")
  val counted = provide (files.Read, streams.Handles) from ref disk {
    count_lines("a.txt")
  }
  assert counted == Ok(2)
}
```

On Windows, `files.Path.from_windows` parses drive letters, UNC shares and
backslashes. `path.windows_text()` renders a path with backslashes.
`files.Path.new` uses portable slash syntax. Joining a string to a path
with a Windows volume interprets the string as a Windows path.
File metadata reports synthetic permission bits. Setting permissions
changes the read-only attribute. Windows access control lists determine
access rights. `files.mounts()` enumerates local volumes and their mount
paths. Windows returns `Unsupported` for `files.volume`, `files.quota` and
`files.devices`. These interfaces require inode counts, Unix owner IDs or
Linux block device counters.

### Processes

`processes.Command.new(program)` passes each argument literally. Use an
absolute path to select a particular executable. `find_executable` searches
the parent’s `PATH` for a bare name. On Windows the launcher uses
`CreateProcessW` and quotes arguments for the C runtime. Windows passes a
single command line to the child. A child with its own parser may interpret
quoting differently. The child inherits the environment by
default. The last `variable` or `without_variable` for a name wins.
`without_inherited_variables` keeps only explicit assignments.

`processes.run` waits for exit and returns an `Output`. Set `output` or
`error_output` to `Redirect.Capture` to keep that stream. `run_with_input`
supplies binary stdin while draining both output pipes. Leave stdin at
`Inherit` when using this operation. The runtime closes stdin after the
last byte and accepts an early close by the child. `Command.capture_up_to`
bounds the combined bytes retained by a run. Exceeding the bound ends the
child and returns `OutOfStorage`. Without a bound, capture uses memory
proportional to the output.

`read_from` opens stdin from a file. `write_to` and `write_errors_to` take
a file and a `processes.WriteMode` of `Replace` or `Append`. Relative paths
resolve in the child’s directory. `merge_errors` sends stderr to the final
stdout destination. `pipeline` connects successive commands with native
pipes and returns the children in order. Leave connected streams at
`Inherit`. If a stage fails to start, the runtime ends and reaps the
stages already running.

Use `spawn` with `Redirect.Pipe` for streaming. Take each pipe once.
Drain stdout and stderr concurrently and close stdin after writing.
`Child.wait` closes any stdin still held by the child handle. A full output
pipe can prevent the child from exiting. `try_wait` and `wait_for` keep the
pipes open and return `Ok(None)` while the child runs. Repeated waits return
the same status. After reaping, `Child.usage` returns the exit accounting
when available. `next_event` also reports stop and continue transitions.
Use `Child.signal` with `Signal.Stop`, `Signal.TerminalStop` or
`Signal.Continue` for job control. `streams.Children` covers these
operations. Timed waits also use `tasks.Run` and `time.sleep` to race a
blocking wait against a timer. Child pipe I/O uses `streams.Transfer`.

Every successful spawn needs a wait or cleanup. `with_child` runs a callback
and calls `finish` when it returns, including when the callback returns an
error. `finish` kills and reaps an uncollected child. `terminate` sends
SIGTERM, waits for a grace period and escalates to SIGKILL. A `wait_for`
timeout leaves the child running. A `run_for` timeout cancels the run and
returns `TimedOut`. Use `Group.New` or `Group.NewSession` for group cleanup
and `signal_group`. By default, cancellation targets only the direct child.

On Windows, a new process group owns a job object. `Kill` and `Terminate`
end the process immediately. Group termination ends the job. Windows
returns `Unsupported` for Unix signals, resource limits, configured
children, process replacement and pseudo-terminal spawning.
`processes.arguments` cannot inspect another process’s command line on
Windows. CPU affinity masks cover one processor group.

`processes.identifiers` enumerates PIDs. Query `info`, `executable`,
`arguments`, `inspect`, `priority` and `affinity` separately. Permissions
and process lifetimes can change between calls. `send_signal` accepts an
explicit process or group ID. Prefer a child handle for a process you own.
The OS can reuse IDs, and the handle rejects signals after reaping.

`processes.identity` reports real and effective IDs. `processes.usage`
reports cumulative CPU time, peak resident bytes, faults, block operations
and context switches. `limit(resource)` reports soft and hard limits for
the caller. `None` denotes infinity. `set_limit` changes the calling process
and requires a separate grant. Lowering a hard limit can be irreversible
for an unprivileged process.

`processes.configure_child(move command, move settings)` attaches
`processes.Settings` to a command. Use the resulting command with
`run`, `run_with_input`, `run_for`, `spawn`, `with_child`, `pipeline` or
`terminals.spawn`. Settings select resource limits, nice value, Linux CPU
affinity, file creation mask, credentials with supplementary groups, and
open files to inherit at descriptors 3 and above. The child sets up file
descriptors before applying resource limits. The parent receives setup and
execution errors. Configured commands resolve relative search path entries
in the child’s working directory.

`processes.replace` replaces the calling process and returns only on error.
It accepts arguments and environment changes. It requires inherited
streams, group and working directory and rejects child settings.

### Terminals

`terminals.open` returns a controller and slave. `terminals.spawn` starts
a session with a controlling terminal and returns its controller and child.
Leave all three streams at `Inherit`. The terminal carries stdin and combined
output. Choose `terminals.Mode.Cooked` for line editing, `NoEcho` to suppress
echo, or `Raw` for binary protocols. Supply positive columns and rows in
`terminals.Size`.

The controller, slave and `console.terminal()` share `terminals.Terminal`.
`terminals.Query` covers attribute snapshots, control characters, queue
lengths, readiness and foreground group queries. `terminals.Configure`
includes queries and permits changes. `enter_raw_mode()` returns the
previous attributes. Pass them to `restore` on exit. Use `attributes` to
save the settings before changing echo or individual control characters.
`resize` changes the window size. A controlling terminal also supports
foreground process groups and platform-specific line discipline numbers.
Use `drain` to wait for transmission, `flush` to discard queued bytes and
`send_break` for a terminal break on devices that support it.

A read appends up to its limit. With a positive limit, `try_read` on a
terminal or child pipe returns `Ok(None)` when no bytes are ready and
`Ok(Some(0))` at EOF. Use `ready` for readiness and `queued` for queue
lengths. `try_write`, `read_for` and `write_for` can transfer fewer bytes
than requested. Close the controller to hang up and wait on the child.

### Host and filesystem telemetry

`system.kernel()` and `system.release()` identify the kernel and OS.
`system.uptime()` includes suspend time. `boot_time()` subtracts uptime
from the wall clock. `load_average()` returns one, five and fifteen minute
averages. Compare successive samples of `processors()` to measure
utilization from cumulative ticks per logical processor. Query `topology()`
separately for physical core count and package and core IDs where available.

`system.memory()` reports physical memory, swap and page size in bytes.
Optional fields distinguish counters the OS publishes. Linux exposes its
estimate of available memory, locked pages and reclaimable slab. macOS
reports wired, compressed and purgeable pages. `pressure()` reports the
macOS pressure level. `memory_stalls()` reports cumulative partial and
full stall durations on Linux. Process CPU times also use `Duration`.

On Linux, `control_group()` locates the calling process’s cgroup v2 mount
through procfs. Absent controller files yield `None` for individual metrics.
`MemoryLimit.Unlimited` represents a present controller with no limit.
A CPU limit reports a period and an optional quota, both durations.
Processor ranges have inclusive endpoints. CPU affinity is available on Linux and Windows.

`files.mounts()` lists mount sources, directories, filesystem types and
options. Linux supplies its mount option list. macOS supplies the common
read-only, execution, set-ID, device and synchronous flags.
`files.volume(path)` reports the filesystem ID, allocation size, capacity
and file counts for an existing path. Free bytes include reserved blocks.
Available bytes exclude blocks reserved for privileged callers.
Pass a mount from `files.mounts()` and a user or group to `files.quota`.
The library selects the mount source or directory for the host OS.
`files.devices()` reports Linux block device counters
from procfs. `network.interfaces()` returns addresses, link flags and
traffic counters. Counters can wrap or reset when a device restarts.

`system.snapshot()` records each host result, including errors, for replay
with `provide system.Telemetry`. `simulation.World` runs scripted programs
and records commands and inputs. A simulated pipeline passes the scripted
output to the next stage. Simulated terminal pairs model byte queues, echo,
attributes, resizing and hangup. They do not emulate the kernel’s line
editor. Simulated process replacement, credential changes, descriptor
inheritance, umask and terminal breaks return `Unsupported`.

### Custom and narrowing capabilities

`capability fun` declares an operation without a body, `capability name`
declares a marker capability (like `run_forever`), and
`capability Name = first, second` groups operations or sets into a set. A type
implements an operation in its defining module with
`capability fun Type.method(self) implements operation` (taking `self` or
`ref self`), and satisfies a set by implementing every operation in it. An
implementing method that also lists the same operation in `can` delegates to
the enclosing provider (used for narrowing, as in `files.FilesWithin`). Custom
capabilities are provided in `main` or in tests.

```strat
capability fun count(item: String) -> UInt64
capability fun take(item: String) -> Bool
capability Inventory = count, take

type StockRoom(counts: Map[String, UInt64])

capability fun StockRoom.count(self, item: String) -> UInt64
  implements count
{
  self.counts.get(item).unwrap_or(0)
}

capability fun StockRoom.take(ref self, item: String) -> Bool
  implements take
{
  if self.counts.get(item) is Some(count) && count > 0 {
    self.counts[copy(item)] = count - 1
    true
  } else {
    false
  }
}

type ReadOnly()

capability fun ReadOnly.take(self, item: String) -> Bool
  implements take
{
  false
}

fun restock_report(item: String) -> String
  can Inventory
{
  if take(item) { "took ${item}" } else { "left: ${count(item)}" }
}

test "custom and narrowing capability" {
  var room = StockRoom(counts: ["apple": 2])
  assert (provide Inventory from ref room { restock_report("apple") }) == "took apple"
  assert (provide Inventory from ref room { provide take from ReadOnly() { restock_report("apple") } }) == "left: 1"
}
```

### Sinks

A *sink capability* is a write-only operation (`sink capability fun`, grouped
with `sink capability Name = ...`) for output that never affects program
results, such as progress reporting or logging. Any function may call a sink
without listing it in `can`. Without a provider, a sink call does nothing
(except `debug.echo`, which writes to standard error by default).

Only `main` can `provide` a sink, taking ownership of a non-panicking,
terminating implementation, so no code can observe whether a sink is active or
what it received.

```strat
import standard.console

sink capability fun advance(activity: String, completed: UInt64, total: UInt64)

fun sum(numbers: List[Int64]) -> Int64
  can panic
{
  var total: Int64 = 0
  for index in 0..numbers.length() {
    advance("adding", completed: index, total: numbers.length())
    total += numbers[index]
  }
  total
}

type Printed(is_quiet: Bool)

capability fun Printed.advance(self, activity: String, completed: UInt64, total: UInt64)
  implements advance
  can console.print_error
{
  if !self.is_quiet { console.print_error("${activity} ${completed}/${total}") }
}

fun main()
  can console.Write, panic
{
  provide advance from Printed(is_quiet: false) {
    console.print_line("${sum([1, 2, 3])}")
  }
}

test "a sink without a provider does nothing" can panic {
  assert sum([1, 2, 3]) == 6
}
```

Pass cheap values to a sink (or a `fun() -> Record` callback when formatting is
expensive, which runs only if a provider is installed). `standard.log` writes
structured records to the `log.record` sink—`log.information("started", fields: [])`
needs no capability, and emits output only when `main` provides `log.record`
(such as `log.ConsoleLog`).

### Testing, `todo`, and `debug.echo`

- `test "name" { ... }` defines a test in a production file or a `.tests.strat`
  file. Tests are type-checked and proved like ordinary functions (declaring
  `can panic` or `can run_forever` when needed). A companion file such as
  `json.tests.strat` can access private declarations in `json.strat`, while
  production code cannot see test files.
- `test group "name" { ... }` shares setup (such as `provide` fakes) across
  member tests. Each member runs the setup in its own isolated process.
- `assert condition` fails the test when false (only valid in tests and
  proofs), and subsequent lines may rely on the asserted fact.
- **Deterministic caching:** tests using at most `panic` and `run_forever` run
  with no real OS capabilities and a fixed hash seed (overridable via
  `STRAT_SEED`), and their results are cached until reached code changes. Tests
  declaring real capabilities (such as `can time.now`) are *external* and never
  cached.
- **Commands:** `strat test [PATH...]`, `--match TEXT`, `--release`,
  `--verbose`. Default per-test time limit is 10 seconds (configurable under
  `[test]`).
- **`todo`** stands for an unimplemented expression whose type comes from
  context. Tests reaching `todo` report *incomplete*, `strat run` and
  `strat build` halt only if execution reaches it, and `strat build --release`
  rejects any reachable `todo`.
- **`debug.echo(text)`** (`standard.debug`) prints a message with its source
  location without requiring a capability (use `debug.show(value)` to format
  any value). Test echoes appear in the test report; programs write them to
  standard error unless `main` provides `debug.echo`.

## 7. Packages and Modules

### Modules, paths, and visibility

- Each production file defines one module: in package `geometry`, `root.strat`
  defines `geometry`, `measure.strat` defines `geometry.measure`, and
  `plane/line.strat` defines `geometry.plane.line` (a nested directory needs no
  parent file). Executables define `main` in `root.strat`, and any standalone
  `.strat` file is its own program.
- Define a type's methods, associated constants and capability
  implementations in the file that declares the type. Methods on variants
  and refinements belong to the carrier's file. A separate file can declare
  a refinement, but only the carrier's file can add methods.
- **Imports (`import`)** apply to the entire file. `import geometry.measure` brings
  `measure` into scope, and `import geometry.measure as distance` binds it as
  `distance`. Two imports in one file cannot introduce the same name. Modules
  in a package may import cyclically.
- **Prelude:** primitive types, `Option`, `Result`, `List`, `Map`, `Set`,
  `String`, `ExitCode`, core bounds (`Comparable`, `Copyable`, `Plain`,
  `Storable`, `Decomposable`, `Constructible`), and `panic`/`run_forever` are
  always in scope and cannot be redefined. Other types and capabilities
  (`files.Path`, `binary.Encoder`, `time.now`) are imported through their
  module.

#### Visibility

| Keyword | Visible to |
|---|---|
| *(none)* | Defining file and its test companion |
| `internal` | Entire package |
| `public` | All packages |
| `public opaque` | All packages can name the type; only its defining package can construct it, access its fields, or destructure it |

Public signatures cannot mention private or internal types.

### Packages, capability grants, and projects

A package manifest (`strat.toml`) declares the package name (one or more
lowercase identifiers joined by `.`, such as `app` or `acme.geometry`),
language version, and dependency capability grants:

```toml
[package]
name = "app"
strat = "0.1"

[dependencies]
geometry = ["console.Write"]

[test-dependencies]
geometry = ["files.Read"]
fixtures = []
```

- **Executables vs. libraries:** a package with a root `main` is an executable;
  otherwise it is a library. `standard` is implicitly available to every
  package. Quote dotted package names in dependency tables
  (`"acme.geometry" = []`).
- **Capability grants:** each dependency entry lists the capabilities it may use
  (`geometry = []` restricts `geometry` to pure code). A grant names a capability
  or a set through its module, as `"console.Write"` or `"files.read_text"`, and
  `"panic"` or `"run_forever"` alone. A capability of another package begins with
  the package's name. Calling a
  dependency function that requires an ungranted capability is a compile error.
- **Test dependencies:** `[test-dependencies]` grants extra packages or
  capabilities to `test` blocks and `.tests.strat` files only (unioned with
  `[dependencies]` when a package appears in both). Production code cannot
  reference test dependencies or declarations in `.tests.strat` files.
- **Projects and external paths:** a parent `strat.toml` with `[project]`
  builds child packages together, configures `[test] time_limit = 10`, and
  includes external packages via `[paths]` (such as `lexer = "../toolchain/lexer"`).
- **CPU features:** In `[build]`, `x86_64_level = "v2"` selects the x86-64
  instruction level (`"v1"` through `"v4"`, default `"v3"`).
  `arm64_features = ["crc", "lse"]` enables CRC instructions and Large System
  Extensions on ARM64. Each feature is optional and may appear once. Apple
  silicon already provides both. Only enable extensions available on every
  CPU that will run the program.
- **Dependency cycles:** packages may depend on each other, though `strat-lint`
  warns on production dependency cycles.
- **Standard library overview:** `standard` includes `json`, `toml`, `csv`,
  `html`, `http`, `tls`, `sqlite`, `cryptography`, `regex`, `compression`,
  `arguments`, `time`, `math`, `url`, `uuid`, and `log`. Run
  `strat-show standard` to explore modules and signatures. Strat also supports
  C FFI, though its use is discouraged except when an application cannot work
  without it.

## 8. Generics, Reflection, and SIMD

### Generic functions and generic types

- **Type parameters** go in brackets with optional bounds
  (`[Element: Comparable + Copyable]`) and are monomorphized per instantiation.
  A type parameter shadows a module type of the same name in its scope.
  Explicit type arguments are written on types
  (`List[String].with_capacity(8)`), not on functions or methods. Calls to
  generic functions and methods infer their type arguments from the expected
  result type (such as a `val` type annotation) and the call arguments.
- Methods inherit the bounds of the type's parameters by position. For
  `Map[Key: Comparable, Value]`, a method on `Map[K, V]` can hash and compare a
  `K`. A method can add bounds. For example, `Map[K, V: Comparable]` also
  permits comparing `V`.

```strat
fun largest[Element: Comparable + Copyable](items: List[Element]) -> Option[Element] {
  var best: Option[Element] = None
  for item in items {
    if best is Some(current) && current >= item {
      continue
    }
    best = Some(copy(item))
  }
  best
}

type Pair[Value](first: Value, second: Value)

fun Pair[Value: Comparable].larger(self) -> view Value {
  if self.first >= self.second { self.first } else { self.second }
}

test "generics" {
  assert largest([3, 9, 4]) == Some(9) && largest(["b", "c", "a"]) == Some("c")
  assert Pair(first: 3, second: 8).larger() == 8
}
```

### Standard bounds and operators

| Bound | Operations | How a type satisfies the bound |
|---|---|---|
| `Comparable` | `==`, `!=`, `<`, `<=`, `>`, `>=`, `ordering.compare`, `min`, `max`, `clamp`, `hashing.hash`, map keys and set elements | Structural equality, ordering, and hashing |
| `Storable` | Stored in channels, cells, or shared across tasks | Contains no escaping views or borrows |
| `Decomposable` | Traverse every runtime component with exhaustive `reflect` | Each runtime field, each element of a tuple or an array, or the base of a refinement, is decomposable |
| `Constructible` | Recursively construct a value from its runtime components | Each field, each element, or the base is constructible and construction can check the invariants |

The compiler infers `Copyable`, `Plain`, `Storable`, `Comparable`,
`Decomposable`, and `Constructible` from a type's runtime fields.

Arithmetic operators (`+`, `-`, `*`, `/`, `%`, compound assignments, and unary
`-`) apply to numeric types (`Int8`–`Int64`, `UInt8`–`UInt64`, `Float32`,
`Float64`, `Integer`, and type parameters bounded by `FixedWidthInteger`,
`SignedInteger`, `UnsignedInteger`, or `FloatingPoint`).

### Structural operations and named methods

Strat infers `Comparable` for records, tuples, and sums from their runtime
fields. `==` always compares runtime fields structurally (including on opaque
types), `<`/`<=`/`>`/`>=` compare fields and variant tags in declaration order,
and equal values hash identically. `Map` and `Set` do not implement
`Comparable`; compare them with `has_equal_entries` and `has_same_elements`.

A named refinement satisfies `Comparable` exactly when its base does.
Equality, ordering, and hashing use the base type's operations.

A method named `compare` has no effect on operators or generic ordering.
For example, `first < second` and `ordering.max(first, second)` use the
structural order of `math.BigInteger`. For numerical order, write
`first.compare(second) == Ordering.Less` or sort with
`numbers.sort_by(math.BigInteger.compare)`.

Several standard library types provide methods to compare logical values
when their representations differ.

| Type | Representation difference | Value comparison |
|---|---|---|
| `math.Decimal` | Scale (`1.0` vs. `1.00`) | `is_same_number`, `compare` |
| `math.BigInteger` | Field order differs from numeric order | `compare` |
| `collections.Deque` | Split between two halves | `has_same_elements` |
| `collections.Heap` | Internal heap arrangement | `==` on `to_sorted_list` |

Method lookup uses the carrier type's namespace; bounds constrain type
arguments and never add methods. Use `standard.ordering` for `compare`, `min`,
`max`, and `clamp`, `standard.hashing` for `hash`, `standard.numbers.signed`
for `signed.absolute`, and `standard.numbers.float_math` for
`float_math.absolute`. String interpolation accepts `String` and primitive
values; custom types format themselves through ordinary methods.

### SIMD vectors

The bound `simd.Lane` of `standard.simd` holds for the ten fixed-width numeric
types (`Int8`–`Int64`, `UInt8`–`UInt64`, `Float32`, and `Float64`), and is
implied by the four numeric bounds. `sizeof` accepts a type parameter with any
of the five.

`simd.Vector128[Element]` holds 16 bytes of lanes (`16 / sizeof(Element)`
lanes). Operations apply lane-wise according to `Element` (wrapping integer
arithmetic, unsigned shifts, float arithmetic), and comparisons return a
`simd.Mask128[Element]` (`bits` packs it into an integer, `select` picks lanes
from two vectors, and `lane(index)` reads one lane). `compare_ieee_equal` and
`compare_ieee_less` follow IEEE 754 NaN semantics.

```strat
import standard.simd

fun find_tag(tags: List[UInt8], offset: UInt64, tag: UInt8) -> UInt64
  requires offset + 16 <= tags.length()
  ensures forall i in 0..16 => (((result >> i) & 1) == 1) == (tags[offset + i] == tag)
{
  simd.Vector128.load(tags, offset).compare_equal(simd.Vector128.splat(tag)).bits()
}
```

### Reflection and codecs

`reflect` inspects a type's structure at compile time, and `construct` builds a
value from its parts while checking declared runtime invariants. Reflection
visits the runtime fields of opaque types across package boundaries.

A named refinement matches its own arm, `Refinement(base)`, where `base.Type`
is the refined type and `base.get(value)` widens to it. `construct` initializes
the base, checks the runtime invariant, and yields `None` when it fails. A
refinement of a refinement unwraps one layer at a time, and a type that only
names a variant union is a refinement of that union without an invariant.

```strat
type Percent: UInt8
  invariant self <= 100

fun describe[T](value: T) -> String {
  reflect T {
    UInt8 => "${value}"
    Refinement(base) => "${T.name} ${describe(base.get(value))}"
    _ => "other"
  }
}

fun percent(value: UInt8) -> Option[Percent] {
  reflect Percent {
    Refinement(base) => construct Percent { base = value }
  }
}

test "a refinement is reflected through its base" {
  val half: Percent = 50
  assert describe(half) == "Percent 50"
  assert percent(100) is Some(_) && percent(101) is None
}
```

An exhaustive `reflect` over a `Decomposable` type parameter without `_` must
include a `Refinement` arm (numeric bounds such as `SignedInteger` exclude
refinements). An unbounded type parameter may instantiate to a non-decomposable
type such as a function, so its `reflect` requires a `_` arm.
`Tuple(elements)` iterates elements just as `Record(fields)` iterates fields;
in `Array(elements)`, `elements.Type` is the element type, `elements.length()`
is the length, and `elements.get(value)` views the array as a list.

```strat
fun count_numbers[Value](value: Value) -> UInt64
  can panic
{
  reflect Value {
    Int64 => 1
    Array(elements) => elements.get(value).length()
    Tuple(elements) => {
      var count: UInt64 = 0
      for element in elements { count += count_numbers(element.get(value)) }
      count
    }
    _ => 0
  }
}

test "a tuple and an array are reflected" can panic {
  val row: Array[Int64, 3] = [4, 5, 6]
  assert count_numbers((1, "two", 3)) == 2
  assert count_numbers((row, 7)) == 4
}
```

A reflected constructor checks the target's own fields and invariants.
An initializer can supply any value of the required type, including a
function or an existing record with proof fields. The constructor cannot
supply an erased proof field or check a specification-only invariant.
For a sum, these restrictions apply to every variant in the reflected
domain. Reflect a variant union to restrict that domain.

A generic record, sum or refinement arm needs `Constructible` to guarantee
that the target can be built. For a tuple or array arm, `Storable` also
suffices because the target cannot be a view and these shapes have no
proof fields or declared invariants. The initializer still needs to
produce each element. A decoder that constructs the elements recursively
can rely on `Constructible` for that stronger guarantee.

`construct` initializes a tuple or an array in a loop over its elements. The
initializer runs once for each element, in order. An array's `element.index` is
its position.

```strat
fun parse_all[Value: Storable](words: List[String]) -> Option[Value]
  views nothing
{
  reflect Value {
    Array(elements) => construct Value {
      for element in elements { element = parse_word(words.get(element.index)?)? }
    }
    _ => None
  }
}

fun parse_word[Value](word: String) -> Option[Value]
  views nothing
{
  reflect Value {
    Int64 => Int64.parse(word).ok()
    _ => None
  }
}

test "an array is constructed from its elements" {
  val point: Option[Array[Int64, 2]] = parse_all(["3", "-4"])
  val short: Option[Array[Int64, 2]] = parse_all(["3"])
  assert point is Some(values) && values[0] == 3 && values[1] == -4
  assert short is None
}
```

Binary, JSON, and TOML codecs in the standard library are built on reflection:
they encode records, sums, tuples, arrays, and refinements automatically, treat
missing `Option` fields in JSON/TOML as `None`, and return a decoding error if
a decoded value violates its runtime invariant.

```strat
import standard.json

type Account(owner: String, balance: Int64)
  invariant balance >= 0

test "JSON checks the account invariant" {
  val account = Account(owner: "Ada", balance: 10)
  assert json.encode(account) is Ok(text) && {
    val decoded: Result[Account, json.Error] = json.decode(text)
    decoded == Ok(move account)
  }
  val overdrawn: Result[Account, json.Error] = json.decode("""{"owner": "Ada", "balance": -5}""")
  assert overdrawn.is_err()
}
```

## 9. Lambdas and Function Types

### Lambdas and function types

`fun(x) { expr }` writes a lambda. Parameter types flow outside-in from the call
site, and return types are inferred from the body; standalone lambdas annotate
their parameters (`val halve = fun(x: Int64) { x / 2 }`). Capabilities are
inferred from the body. `return` and `?` exit the lambda, not the enclosing
function, and `break`/`continue` cannot target outer loops.

Named functions pass as values wherever their signature fits. Clauses on a
function type go inside parentheses, and a function type with no `can` accepts
only pure, terminating functions. A function type may name its parameters (such
as `fun(index: UInt64) -> Bool`) so its clauses can refer to them.

| Function type | Accepts |
|---|---|
| `fun(Int64) -> Int64` | Pure, terminating function |
| `(fun(String) can console.Write)` | Function that can write to the console |
| `(fun(String) can run_forever)` | Potentially diverging function |
| `(fun(Item) can Granted)` | Callback with polymorphic capabilities |
| `(fun(Item) modifies captures)` | Callback that may modify captured variables |
| `fun ref() -> String` | Repeatable function requiring exclusive access |
| `fun once() -> String` | One-shot function consumed on invocation |
| `(fun(Int64) -> Bool cost time O(1))` | Constant-time predicate |
| `(fun(x: E) -> Out requires P ensures Q)` | Callback with contract clauses |

```strat
type Readings(values: List[Int64], limit: Int64)

fun Readings.trim(ref self) {
  self.values.retain(fun(value) { value < self.limit })
}

test "a lambda reads one field while the call mutates another" {
  var readings = Readings(values: [5, 1, 9, 2], limit: 5)
  readings.trim()
  assert readings.values == [1, 2]
}
```

#### Captures and ownership

Function values have unique ownership (neither `Plain` nor `Copyable`). Pass a
repeatable function by read-only borrow, or move it with `move`.

- **Read-only captures:** captures are read-only by default and borrow only the
  fields the body reads, leaving sibling fields free to mutate (as in
  `Readings.trim` above).
- **Mutable captures (`modifies`):** list modified captures in `modifies`, such
  as `fun(item) modifies total { total += item }` (typed as `modifies captures`).
- **Owned captures and `fun once`:** write `fun() move item { move item }` (before
  `modifies`) to move bindings into a closure. Closures with owned captures are
  `fun once` by default (consumed on call), or retain their owned captures across
  calls when a `fun` or `fun ref` type is expected. A shared function without
  a loan of its own storage also satisfies a `fun once` parameter.
- **Returning closures:** a closure can outlive its enclosing call when it owns
  every runtime capture. Use `views` (such as `views nothing` or
  `views in callback`) on a function type or return signature when bounding
  borrow dependencies.

#### Exclusive invocation

Use `fun ref` for a repeatable function that updates private state.
The expected type selects the invocation mode. Each call needs
exclusive access to the function until the call and any loans of its
storage end.

```text
var pending = true
var take: fun ref() -> Bool = fun() move pending {
  val previous = pending
  pending = false
  previous
}
val first = ref take()
val second = ref take()
```

The first call returns `true` and the second returns `false`. Each
writable capture must be an owned variable whose type satisfies
`Storable`. A scoped function can also borrow read-only inputs.
Use `modifies captures` on an ordinary function to update a caller's
variable. Exclusive functions cannot declare that effect.

In `step: ref fun ref()`, the first `ref` borrows the slot and the
second requires exclusive invocation. A parameter of type `ref fun()`
holds an ordinary function. A parameter of type `fun ref()` only gives
read access. Use `ref (worker.step)()` to call a field and `ref step()?`
to propagate a failed call. An exclusive call cannot appear in a
specification. A mutable callback parameter with its own preconditions,
postconditions, conditional capabilities or costs can be invoked but
cannot be replaced or passed on as a mutable slot.

#### Lending closures

Use `(fun() -> view String views self)` for a repeatable function that
can return a view of a string it owns. The clause permits the result to
borrow the callable's storage and the loans in its environment. A method's
own `views self` still refers to its receiver.

For example, `val read: (fun() -> view String views self) = fun() move text { text }`
moves an owned string into a reader. The caller can invoke `read()`
again while an earlier view remains live. The owner must stay in place
through the last use of each view. This move happens too early.

```text
val seen = read()
val moved = move read
seen.length()
```

A helper taking `source: (fun() -> view String views self)` can return
`source()` under `views source`. If the helper takes an explicit view
of the function, `views in source` suffices. Taking ownership and then
dropping the reader would invalidate the result.

List all permitted sources. A callback of type
`(fun(input: String) -> view String views self, input)` can return
either string. Omitting the clause keeps the ordinary rules for inputs
and borrowed captures. It excludes a view of private storage.
`views nothing` excludes both the environment and the arguments.

A lender can satisfy `Storable` while its returned view borrows the
owner. A shared function must exclude exclusive result loans for every
instantiation. Use `view T` for a generic shared result. A lender
cannot convert to a one-shot callback.

An exclusive function can also lend a whole writable capture.
For example, given a variable `items: List[Int64]`, the following
function lends its list.

```text
var open: (fun ref() -> ref List[Int64] views self) = fun() move items { ref items }
(ref open()).push(5)
```

The inner `ref` calls the lender. The outer `ref` calls `push`.
To pass the result to a mutable parameter, write `append(ref open())`.
The result must have type `ref T` with `T: Storable` and the only
source must be `self`. An element, slice or borrowed capture cannot
supply this loan. While a result borrows an exclusive function, the
caller cannot invoke, move or replace the function.

#### Storable closures

Use `fun once storable() -> String` for a job that a channel can retain.
For example, a function with that return type can return
`fun() move text { move text }` for an owned string. The receiver owns the
job. Calling it consumes the job and returns the string. Discarding the
job releases the string.

Use `fun storable() -> UInt64` for a repeatable handler. The binding
`val length: fun storable() -> UInt64 = fun() move text { text.length() }`
keeps the string for repeated calls. Two tasks can invoke the handler
through separate views of a `tasks.Shared` value. A shared view cannot
invoke a one-shot job. To run a job from a cell, take it from an
`Option` inside `Cell.update` and invoke it after the update returns.

Use `fun ref storable()` to transfer a stateful handler to another
task. The receiving task needs exclusive access to invoke it.

All three types satisfy `Storable`. Each runtime capture needs an explicit
`move` and must itself satisfy `Storable`. This includes scalar captures
and generic parameters. A record containing a view fails the bound.
A storable closure cannot declare `modifies captures`. Pass mutable
state as a `ref` argument or capture a synchronized handle. The usual
rules for result views, capabilities and contracts apply at invocation.

A qualified expected type or an unresolved `T: Storable` argument
can qualify a fresh lambda or a named function. The bound alone leaves
the usual multiplicity inference in place. Write the repeatable type
explicitly when the lambda owns captures and needs to run repeatedly.
An ordinary binding stays ordinary even if its initializer captures
nothing. Moving a qualified owner into an ordinary binding forgets the
guarantee. Mutable slots require matching types. To turn a repeatable
owner into a storable one-shot job, wrap it in `fun() move read { read() }`.

A qualified closure with runtime captures allocates one environment
at construction, even for a scoped call. A named function or a
captureless lambda needs none. Moving or invoking a job allocates no
additional environment. A queue can still allocate space for messages.
A job that captures a handle to its own cell or channel can create a
reference cycle. Take the job or drain the queue to break the cycle
before dropping the last external handle.

### Capability parameters and callback contracts

- **`[capability Granted]`** declares a capability parameter among the generic
  parameters. `can Granted` instantiates it with the callback's effects, giving
  higher-order functions polymorphic effects and *polymorphic termination*
  (since `run_forever` is a capability).
- **Callback contracts:** a function-typed parameter can declare `requires` and
  `ensures`, and the enclosing function can refer to a callback's postcondition
  via `callback.ensures(input, output)` (or call `callback(input)` directly
  when it is pure). Lambdas infer their contract from their body.
- **Conditional capabilities:** guards like `can panic unless x > 0` survive in
  function values and callback types (`(fun(x: Int64) -> Int64 can panic unless x > 0)`),
  so `values.map(half)` needs no `panic` when the caller proves every element
  is positive.

```strat
import standard.console

fun visit_all[Item, capability Granted](items: List[Item], visit: (fun(Item) can Granted))
  can Granted
{
  for item in items { visit(item) }
}

fun pick[capability Granted](
  items: List[UInt8],
  choose: (fun(count: UInt64) -> UInt64 can Granted requires count > 0 ensures result < count),
) -> UInt8
  can Granted
  requires items.length() > 0
{
  items[choose(items.length())]
}

fun mapped[capability Granted](value: Option[Int64], transform: (fun(Int64) -> Int64 can Granted)) -> Option[Int64]
  can Granted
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

test "lambdas, capability parameters, and callback contracts" {
  var screen = console.CapturedConsole.new(input: [])
  provide console.Write from ref screen {
    visit_all(["a", "b"], fun(name) { console.print_line(name) })
  }
  assert screen.captured_output() == "a\nb\n"
  assert pick([1, 2, 3], fun(count) { count - 1 }) == 3
  assert mapped(Some(4), fun(inner) { inner / 2 }) == Some(2)
}
```

## 10. Concurrency

`concurrent { ... }` runs each statement in the block as a task and joins at
block exit, leaving any `val` bindings in scope afterward; `concurrent for`
runs each iteration as a task. Both require the set `tasks.Run` (declared
with `can tasks.Run` or supplied via `provide`, as with `tasks.SeededTasks` in
tests) and enforce Strat's ownership rules to prevent data races.

Branches may use the enclosing function's capabilities and may exit early
(`?`, `return`, `break`), which cancels all sibling tasks and waits for them to
finish before leaving. Blocking capability calls in a cancelled task return
immediately (`Err(SystemError.Cancelled)`, `None`, or `Unit`);
`tasks.is_cancelled()` checks cancellation directly, and `tasks.suspend()` lets
other tasks run.

- **`tasks.SeededTasks.new(seed)`** schedules tasks deterministically in tests
  (panicking on deadlock and looping without a measure, so tests providing it
  declare `can panic, run_forever`).
- **`standard.tasks` primitives:** `Channel` (message passing; `send`/`receive`
  use `run_forever`), `Cell` (synchronized value; terminates), `Shared`
  (reference-counted immutable value with O(1) cloning), `Counter`
  (atomic counter; terminates), `Limiter` (concurrency cap), `Pool`
  (resource reuse), and `with_timeout(limit, work)` (cancels work after a
  `Duration`).
- **Shared mutable capabilities:** when `tasks.Run` is in scope, a provider
  with a `ref self` method serializes its calls automatically with a lock (and
  its operations cannot take effectful callbacks). Read-only providers need no
  lock.

```strat
import standard.files
import standard.tasks

fun same_contents(first: String, second: String) -> Result[Bool, SystemError]
  can tasks.Run, files.read_text
{
  concurrent {
    val one = files.read_text(files.Path.new(first))?
    val two = files.read_text(files.Path.new(second))?
  }
  Ok(one == two)
}

fun produce_and_consume() -> List[Int64]
  can tasks.Run, run_forever
{
  val channel: tasks.Channel[Int64] = tasks.Channel.new(capacity: 0)
  concurrent {
    {
      for number in 1..=3 {
        if channel.send(number) is Err(_) {
          break
        }
      }
      channel.close()
    }
    val received = {
      var numbers: List[Int64] = []
      while channel.receive() is Some(number) {
        numbers.push(number)
      }
      move numbers
    }
  }
  received
}

fun double_all(numbers: ref List[Int64])
  can tasks.Run, panic
{
  concurrent for number in ref numbers {
    number *= 2
  }
}

test "concurrent reads and channels" can panic, run_forever {
  var disk = files.MemoryFiles.new()
    .with_text(files.Path.new("a"), contents: "abc")
    .with_text(files.Path.new("b"), contents: "de")
  assert (provide files.Read from ref disk, tasks.Run from tasks.SeededTasks.new(1) { same_contents("a", "b") }) == Ok(false)
  assert (provide tasks.Run from tasks.SeededTasks.new(7) { produce_and_consume() }) == [1, 2, 3]
  var numbers = [1, 2, 3]
  provide tasks.Run from tasks.SeededTasks.new(3) { double_all(ref numbers) }
  assert numbers == [2, 4, 6]
}
```

### The main thread

Tasks may resume on different OS threads after suspending, whereas UI libraries
such as AppKit, SDL, and GLFW require calls to stay on the process's main
thread. `main_thread.hold` pins a callback to the main thread across sleeps,
channel operations, and nested `concurrent` blocks:

```strat
import standard.main_thread
import standard.tasks

fun draw_until_closed(events: tasks.Channel[String]) -> List[String]
  can main_thread.Hold, tasks.Run, run_forever
{
  main_thread.hold(fun() {
    var drawn: List[String] = []
    while events.receive() is Some(event) {
      if event == "close" { break }
      drawn.push(move event)
    }
    drawn
  })
}

test "a window draws each event until it closes" can panic, run_forever {
  val events: tasks.Channel[String] = tasks.Channel.new(capacity: 3)
  val drawn = provide (tasks.Run, main_thread.Hold) from tasks.SeededTasks.new(1) {
    for event in ["key", "mouse", "close"] {
      val _ = events.send(copy(event))
    }
    draw_until_closed(events)
  }
  assert drawn == ["key", "mouse"]
}
```

- No other task runs on the main thread during a hold, while other tasks keep
  running on worker threads. Branches of a `concurrent` block inside a hold run
  on worker threads and must not call main-thread-only APIs.
- A child branch that calls `main_thread.hold` while its parent holds the main
  thread deadlocks (caught by `tasks.SeededTasks`); return results from the
  branch and perform main-thread work in the parent.
- Poll for UI events (such as `SDL_PollEvent`) rather than entering a blocking
  C run loop, and keep OpenGL context activation and drawing inside one hold.

## 11. Proof Engineering and Cost Bounds

### Specifications

Clauses, invariants, and proofs use Strat's specification language:

| Form | Meaning |
|---|---|
| `forall i in 0..n => P(i)` | Universal quantifier over a range or collection (also executable in code) |
| `exists x in xs => P(x)` | Existential quantifier over a range or collection (also executable in code) |
| `forall x: Int64 => P(x)` | Universal quantifier over a type (specifications only) |
| `forall x: Node in tree => P(x)` | Universal quantifier over subterms of a value (specifications only) |
| `A ==> B` | Logical implication |
| `old(expr)` | Entry value of `expr` in `ensures` and `cost` |
| `identical(a, b)` | Value identity for any type |
| `xs.model()` | Mathematical `Sequence`, `FiniteSet`, or `FiniteMap` view of a collection |

A quantifier in code evaluates its collection once, before the first element.

Collection equality agrees with equality of the models. `Sequence` supports
indexing, slicing, `length`, `append`, `concatenate`, `reversed`, `contains`,
and `is_permutation_of`; `FiniteSet` supports `size`, `contains`, `insert`, and
`remove`; `FiniteMap` supports `size`, `contains_key`, `get`, `insert`, and
`keys`. Use `identical` when a proof needs identity instead of logical equality.

Arithmetic in specifications uses exact `Integer` (no overflow, mixed integer
comparisons allowed). Only `proof fun` declarations and pure terminating
functions (or capability-polymorphic functions given a pure callback) may appear
in specifications.

### Proof functions

A `proof fun` is an erased specification function that can use exact `Integer`
arithmetic, type-domain quantifiers, and proof-only types (`Sequence`,
`FiniteSet`, `FiniteMap`). Callers see only its `ensures` contract unless it is
marked `transparent proof fun`, which exposes its body directly to the prover.

| Declaration | Compiled | Body | Use for |
|---|---|---|---|
| Pure `fun` | Yes | Runtime code | Computations called at runtime and in specifications |
| `proof fun` | No | Specification | Specification predicates, mathematical helpers, and `model` methods |
| `theorem` | No | Proof | Lemmas proved from `requires` to `ensures`, including by induction |

```strat
type BoundedCounter(value: UInt64, limit: UInt64)
  invariant self.value <= self.limit

transparent proof fun BoundedCounter.model(self) -> Integer {
  self.value
}

fun BoundedCounter.increment(ref self)
  requires self.value < self.limit
  ensures self.model() == old(self.model()) + 1
{
  self.value += 1
}

test "proof functions" {
  var counter = BoundedCounter(value: 0, limit: 3)
  counter.increment()
  assert counter.value == 1
}
```

### Theorems, `proof` blocks, `by bit_vector`, and `by evaluation`

- **`theorem`**: an erased lemma (`requires` assumptions, `ensures`
  conclusions). Recursive theorems with `decreases` prove by induction;
  `assert forall i in ... => { ... }` instantiates a theorem across elements.
- In a function body, **`proof`** erases one statement. Write
  `proof lemma(x)` for a theorem call, `proof assert x > 0` for a static
  assertion, or `proof steps += 1` to update a proof variable. The prefix
  covers the entire statement, including every branch of an `if` or `match`.
  A proof statement cannot change runtime state or supply the function's result.
- **`proof val` and `proof var`** bind names in the enclosing scope. Later
  proofs and specifications can read these bindings. Runtime code cannot.
  A **`proof { ... }`** block introduces a nested scope. Inside the block,
  use ordinary `val` and `var` for local proof bindings.
- **`choose` / `proof choose`**: existential elimination (`choose x: T where P(x)`
  or `choose x in domain where P(x)`) that proves `exists ... => P(x)` and
  introduces an erased witness `x`.
- **`proof` fields and parameters**: erased fields on records/variants
  (`type Counter(value: Int64, proof steps: Integer)`) and erased parameters on
  functions (`proof witness: Integer`, `proof log: ref Sequence[Integer]`).
  They occupy no runtime memory, are ignored by `Plain`, `Copyable`,
  `Comparable`, and `Decomposable`, and are omitted from compiled code.
- **`assert cond by bit_vector`**: discharges bitwise integer and boolean
  assertions with Z3's bit-vector theory (using bounds established in enclosing
  `requires` or `if` guards).
- **`assert cond by evaluation`**: evaluates a pure compile-time constant
  expression during `strat check` and exposes the fact to the prover (useful
  for lookup tables; prefer `ensures` for ordinary functions).

```strat
type TrackedCount(value: UInt64, proof steps: Integer)
  invariant steps == value

fun advance_tracked(count: ref TrackedCount, limit: UInt64)
  requires count.value <= limit
  ensures count.steps == limit
{
  proof val start: Integer = count.steps
  proof var added: Integer = 0
  while count.value < limit
    invariant count.value <= limit
    invariant count.steps == start + added
    decreases limit - count.value
  {
    count = TrackedCount(value: count.value + 1, steps: count.steps + 1)
    proof added += 1
  }
}

test "proof fields and proof bindings erase at runtime" {
  var count = TrackedCount(value: 1, steps: 1)
  advance_tracked(ref count, limit: 4)
  assert count == TrackedCount(value: 4, steps: 4)
}
```

```strat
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

fun low_bit(value: UInt64) -> UInt64
  ensures result == value % 2
{
  proof {
    assert (value & 1) == value % 2 by bit_vector
  }
  value & 1
}

val small_squares: List[UInt64] = [0, 1, 4, 9]

fun square_below_four(index: UInt64) -> UInt64
  requires index < 4
  ensures result <= 9
{
  proof {
    assert small_squares.length() == 4 by evaluation
    assert forall i in 0..small_squares.length() => small_squares[i] <= 9 by evaluation
  }
  small_squares[index]
}

test "theorems, bit_vector, and evaluation" {
  assert low_bit(7) == 1
  assert square_below_four(3) == 9
}
```

### Cost bounds

A `cost` clause proves resource bounds from the body and callees' `cost`
clauses (every function called from a cost-bounded function must also state a
`cost` clause). Bounds may use parameters, fields, pure methods, `log(n)`
(smallest integer >= log₂(n + 1), with `log(0) == 0`), `power(base, exp)`,
`potential(value)`, and `time(callback)`.

A function's `cost` clause reads state as `ensures` does: a `ref` parameter
names its value at return, and `old(...)` names its value at entry. Without a
loop `cost` clause, the prover multiplies the loop's iteration bound by a
single-iteration bound; add a loop `cost` clause (stating cumulative cost so
far) when that estimate is too loose (such as halving loops) or varies per
iteration (nested loops over `visited`).

| Clause | Guarantee |
|---|---|
| `cost time O(f)` | Asymptotic time bound |
| `cost allocations == 0` | Zero heap allocations |
| `cost allocated_bytes <= n` | At most `n` bytes allocated |
| `cost calls(visit) == items.length()` | Exact callback invocation count |
| `cost calls(visit, weight: fun(call) { call.entry.child }) <= size - 1` | Upper bound on the sum of child sizes |
| `cost amortized time O(1)` | Amortized bound on a type declaring `cost potential` (such as `type Meter(credit: UInt32) cost potential credit`), or a function with a `ref`/`move` parameter of such a type |
| `cost expected time O(f)` | Expected-case bound for randomized functions (paired with a worst-case bound) |

```strat
fun halvings(value: UInt64) -> UInt64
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

type Reader(text: String, position: UInt64)
  invariant position <= text.length()

fun Reader.skip_digits(ref self)
  modifies self.position
  ensures old(self.position) <= self.position
  cost time O(self.position - old(self.position))
{
  while self.position < self.text.length() && self.text.byte(self.position).is_ascii_digit()
    invariant old(self.position) <= self.position
    cost time O(self.position - old(self.position))
  {
    self.position += 1
  }
}

test "cost bounds" {
  assert halvings(0) == 0 && halvings(12) == 4
  var reader = Reader(text: "12ab", position: 0)
  reader.skip_digits()
  assert reader.position == 2
}
```

#### Generic, callback, and amortized costs

- **Type-parameter costs:** `Comparable[Element].time` and `Copyable[T].time`
  (plus `allocations` and `allocated_bytes`) bound per-element operations in
  generic code (such as `O(items.length() * Comparable[Element].time)`).
- **Callback costs:** use `time(visit)`, `allocations(visit)`, or
  `allocated_bytes(visit)` for a uniform bound, `cost time O(1) + total_time(visit)`
  to separate local from delegated work, or `calls(visit, weight: fun(call) { ... })`
  (reading `call.entry.<param>`, `call.exit.<param>`, and `call.result`) for
  weighted call sums. Callback types may also state input-dependent costs such
  as `(fun(inner: ref Cursor) cost time O(old(inner.remaining) - inner.remaining))`.
- **Amortized costs:** `cost amortized time O(...)` accounts for potential
  stored in `ref` and `move` values; callers observe it as an ordinary `O(...)`
  bound (so calling `List.push` once per item satisfies plain
  `cost time O(items.length())`). Mutually recursive functions can append a
  literal phase to `decreases` (such as `decreases remaining, 1`) when handing
  off between phases.

## Appendix: The strat Command

| Command | Effect |
|---|---|
| `strat new NAME` | Create package `NAME` in a new directory |
| `strat check [FILE]` | Report all diagnostics for the project and dependencies; prove the code once it has no errors |
| `strat test [PATH...]` | Check and run uncached tests (`--match TEXT`, `--release`, `--verbose`) |
| `strat run [--release] [FILE] [ARG...]` | Build and run (use `--` before args starting with `-` or ending in `.strat`) |
| `strat build [-o PATH] [--release] [--target TARGET] [FILE]` | Build an executable (`--release` optimizes and rejects reachable `todo`) |
| `strat install [DIRECTORY \| FILE]` | Release build installed into `~/.strat/bin` (`--root DIRECTORY`, `--name NAME`) |

- **Single-file mode:** passing a `.strat` file runs the command on that file
  as a standalone package depending only on `standard` (no manifest needed).
  For `strat test`, a `.strat` file inside the current project selects that
  file's tests instead.
- **Common flags and exit codes:** every command accepts `-C DIRECTORY`, and
  every command except `new` accepts `--json`, `--verbose` (`-v`), and
  `--skip-proofs`. `--verbose` shows detailed compiler steps and, for `test`,
  lists every passing test. Exit codes are `0` (ok), `1` (code error), and `2`
  (invocation/tool error).
- **Building for another system:** `--target` names `linux-x86_64`,
  `linux-arm64`, `linux-x86_64-musl`, `linux-arm64-musl`,
  `macos-arm64`, `windows-x86_64`, `windows-arm64`,
  `wasm32-wasi` (run with `STRAT_WASM_RUNNER`),
  or `wasm32-browser` (using `[browser]` `types`/`exports` in `strat.toml` and
  `standard.browser.fetch`). Cross-compiling C bindings requires `clang`,
  including for the standard library when the target lacks a native archive.
  Set `STRAT_CFLAGS` to name the target's headers and libraries with
  `-isysroot` for macOS or `--sysroot` for Linux.
- **Environment variables:** `STRAT_CC`, `STRAT_CFLAGS`, `STRAT_Z3`, and
  `STRAT_WASM_RUNNER` override the C compiler, foreign C flags, Z3 path, and
  WASI runner. Builds keep frame pointers and the names of functions; set the
  x86-64 CPU level under `[build]` in `strat.toml`.
- **Companion tools:** `strat-show PATH...` prints signatures for any module,
  type, or definition (for example, `strat-show List`, `strat-show String.split`,
  `strat-show standard.json`; accepts `--body`, `--json`, and `-C DIRECTORY`).
  `strat-format` formats Strat source files, `strat-lint` reports unused
  bindings, imports, capabilities, dependencies, unreachable code, and `todo`
  holes, `strat-doc` generates HTML API documentation, and `strat-diff` lists
  public API changes between Git revisions.
