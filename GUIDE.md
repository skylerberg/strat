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
  annotations. Functions mutate only `mut` parameters.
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
2. [Ownership and Views](#2-ownership-and-views)
3. [Types, Invariants, and Pattern Matching](#3-types-invariants-and-pattern-matching)
4. [Contracts, Termination, and Testing](#4-contracts-termination-and-testing)
5. [Error Handling and Capabilities](#5-error-handling-and-capabilities)
6. [Packages, Modules, and Collections](#6-packages-modules-and-collections)
7. [Generics and Bounds](#7-generics-and-bounds)
8. [Lambdas and Function Types](#8-lambdas-and-function-types)
9. [Concurrency](#9-concurrency)
10. [Proof Engineering and Cost Bounds](#10-proof-engineering-and-cost-bounds)
11. [Calling C](#11-calling-c)

Appendix: [The strat Command](#appendix-the-strat-command).

## 1. Toolchain and Basics

### Setup and commands

The `strat` binary checks, tests, builds, and runs Strat code on Linux (x86-64
and ARM64) and macOS (ARM64). It requires a C compiler for foreign code (`clang`
or `cc`, override with `STRAT_CC`) and Z3 5.3.3 (`z3`, override with `STRAT_Z3`)
on `PATH`. A program for Linux needs glibc 2.34 or later; systems with musl, such
as Alpine, are not supported.
The standard library still has C behind printing, files, and tasks, so a program
that uses them needs a C compiler, and so does `strat test`. A program that only
computes does not.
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
use standard.console

fn main(arguments: List[String]) -> ExitCode
  can console.print_line
{
  console.print_line("Hello, world!")
  ExitCode.success
}
```

- `fn main` takes either no parameters or a `List[String]` of command-line
  arguments (starting with the program name), and returns `Unit` (exit status
  `0`) or an `ExitCode`.
- `can console.print_line` declares the I/O capability; without it, `strat check`
  rejects the call.
- The final expression of a block is its return value. Strat has no semicolons:
  line breaks end statements except inside `(...)` or `[...]`, or when the next
  line continues an expression (such as `+`, `&&`, `.`, or `else`).

Run `strat check` to verify, `strat test` to run tests, `strat run` to build
and run, `strat build` for a release binary, and `strat-show PATH` to inspect
signatures. Single-file programs need no manifest: `strat run hello.strat`
checks, builds, and runs the file directly, and `check`, `build`, `test`, and
`install` accept a `.strat` file the same way. See the
[Appendix](#appendix-the-strat-command) for all commands and flags.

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

- `let` binds an immutable variable; `var` binds a mutable variable.
- Values, functions, fields, and modules use lowercase identifiers
  (`[a-z][a-z0-9_]*`). Use `lower_snake_case` by convention. Consecutive
  and trailing underscores are valid, as in `user__name` and `match_`.
- Types, variants, bounds, and capabilities use `UpperCamelCase`
  (`[A-Z][a-zA-Z0-9]*`).
- A local binding shadows an earlier binding of the same name until the
  end of its scope. In `let x = f(x)`, the argument refers to the previous
  `x`. Each parameter list, pattern, or set of concurrent branches must
  bind distinct names.
- **Unused non-`Unit` expression values** are errors (use `let _ = expr` to
  discard explicitly). `strat-lint` reports unused bindings, imports,
  capabilities, dependencies, unreachable code, and `todo` holes.

A top-level `let` declares a compile-time constant with an explicit type,
evaluated into static data from a pure, terminating expression. During constant
initialization, each use of another constant supplies an independent value.
A pure call can take that value as `own` and change it without changing the
original constant. At runtime, constant storage is read-only. Type-level
counts such as array lengths accept `UInt64` constants built from integer
literals, integer operators, and other such constants.

```strat
let seconds_per_hour: UInt64 = 60 * 60

fn to_seconds(hours: UInt64) -> UInt64
  requires hours * 60 * 60 <= UInt64.maximum
{
  hours * 60 * 60
}

let seconds_per_day: UInt64 = to_seconds(24)

test "variables and constants" {
  let width = 5
  var area = width * 3
  area += 1
  assert area == 16
  assert seconds_per_hour == 3600
  assert seconds_per_day == 86400
}
```

Strat has no mutable globals: `var` is local to functions.

### Primitive types and conversions

Integer literals default to `Int64` unless given an expected type, as in
`let small: UInt8 = 3`. At an expected float type, as in
`let half_turn: Float64 = 180`, the literal must have an exact value in that
type. An empty collection requires an expected type, as in
`var names: List[String] = []`.

| Type | Notes |
|---|---|
| `Int8`, `Int16`, `Int32`, `Int64` | Signed integers; integer literals default to `Int64` |
| `UInt8`, `UInt16`, `UInt32`, `UInt64` | Unsigned integers; sizes and lengths are `UInt64` |
| `Float32`, `Float64` | IEEE 754 floats (never panic: `/ 0.0` produces infinity/NaN); default `Float64` |
| `Bool` | `true` or `false`; no implicit truthiness |
| `Character` | Unicode scalar value; tagged literal `Character"é"` |
| `String` | UTF-8 text; `"${expr}"` interpolation; no `+` operator ([Chapter 6](#strings)) |
| `Unit` | Single value `Unit`; the return type when `->` is omitted |
| `Never` | Uninhabited type of diverging expressions (`return`, `break`, `continue`) |
| `Array[Element, count]` | Fixed-size inline array; literal `[a, b, c]` when an array type is expected |

Radix prefixes and decimal exponent markers accept either case. For example,
`0XFF`, `0B1010`, `0O755`, and `1E9` have the same values as `0xff`, `0b1010`,
`0o755`, and `1e9`.

**Integer types never convert implicitly.** Use `standard.numbers.integers`
for conversions. `from_integer` requires a proof that the value fits or the
`panic` capability. `try_from_integer` returns a `Result`. The operator
`value fits Target` tests whether a numeric value is in range of a fixed-width
integer type, and `sizeof(T)` gives the byte size of `T` as a `UInt64`. The
module also provides `to_float64`, `to_float32`, and `try_from_float64`.

```strat
use standard.core
use standard.numbers.integers

test "primitives and conversions" {
  let mask: UInt8 = 0b1010_0101
  let color: UInt32 = 0xFF8800
  let permissions: UInt16 = 0o755
  let wide: UInt64 = integers.from_integer(mask)
  let flags: Array[Bool, 3] = [true, false, true]
  let narrowed: Result[UInt8, core.ConversionError] = integers.try_from_integer(wide * 2)
  assert color == 16746496 && permissions == 493
  assert wide == 165 && integers.to_float64(wide) == 165.0
  assert narrowed.is_err() && !(wide * 2 fits UInt8) && sizeof(UInt32) == 4
  assert Character"é" != Character"e" && flags[2]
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
use standard.numbers.integers

fn add_in_range(left: UInt8, right: UInt8) -> UInt8
  requires left + right <= UInt8.maximum
{
  left + right
}

fn add_checked(left: UInt8, right: UInt8) -> Option[UInt8] {
  integers.checked_add(left, right)
}

fn add_clamped(left: UInt8, right: UInt8) -> UInt8 {
  integers.saturating_add(left, right)
}

fn add_or_panic(left: UInt8, right: UInt8) -> UInt8
  can panic unless left + right <= UInt8.maximum
{
  left + right
}

test "overflow handling" {
  assert add_in_range(100, right: 155) == 255
  assert add_checked(200, right: 55) == Some(255)
  assert add_clamped(200, right: 100) == 255
  assert add_or_panic(100, right: 155) == 255
}
```

- **State what an overflow means; never clamp it away to satisfy the prover.**
  Use `requires` when the caller must guarantee the bound. Use `checked_*` or
  an `if` guard when the failure is part of the result. Use
  `can panic unless <bound>` when a crash is the right outcome: callers that
  prove the bound need no `panic`. Plain `can panic` propagates to every
  caller and disables the proofs of that function's failing operations.
- **Use `saturating_*` and `wrapping_*` only when the clamped or modular value
  is the intended result**, as in `add_clamped`, or as the specification of a
  hash or a codec requires.
- **Arithmetic in contracts is exact** (`Integer`), so `left + right <= UInt8.maximum`
  cannot itself overflow.

### Names

`public` and `use` introduce declarations and imports at the top level.
Inside a function, both are ordinary names. `concurrent` introduces a block
or a `for` loop. `forall` and `exists` introduce quantifiers before a binder.
For example, `exists(item)` calls a function and `exists item in items => item.valid`
quantifies over a collection.

A lowercase keyword can name a field or method, as in `item.view` and
`pattern.match(text)`. Use an explicit label in a pattern to bind a field
to a different name, as in `let (view: contents) = item`. A keyword can also
appear in an import path. If the last component is a reserved keyword,
give it an alias, as in `use match as patterns` and `patterns.one()`.
The import `use match.tools` needs no alias because it introduces `tools`.

### Functions and control flow

- A call supplies every argument in parameter order. Arguments evaluate from
  left to right. A label on an argument is optional and must name the
  parameter at its position, as in `resize(image, width: 800, 600)`.
- An assignment evaluates the indices of its target, then its value, and then
  selects the element that it writes. `place += value` reads `place` before it
  evaluates `value`.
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
fn greeting(name: String, punctuation: String) -> String {
  "Hello, ${name}${punctuation}"
}

fn describe_count(count: UInt64) -> String {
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
    mut seen.push(value)
  }
  assert seen == [1, 3, 4]
}
```

## 2. Ownership and Views

Every variable owns its value, and no two names alias a mutable value. Values
are freed when their owner goes out of scope. There is no garbage collector, no
stored references, and no lifetime annotations.

### Copying and moving

The compiler infers copying from a type's runtime fields. A generic function
can require `Plain` or `Copyable` when it needs to copy a value.

- **`Plain`**: fixed-size stack data with no heap allocations (numbers, `Bool`,
  `Character`, and records/sum types/arrays built solely from `Plain` types).
  `Plain` values copy implicitly.
- **`Copyable`**: heap-owning types (`String`, `List`, `Map`, `Set`, and types
  containing them). Write `copy value` to copy one explicitly.
- **Non-`Copyable`**: unique resources such as open file handles.

The prefix in `copy item.name` copies the field. Use `(copy item).name` to
copy the record first. A call such as `copy(item)` with no intervening space
calls a function named `copy`.

Use `==` and `!=` for equality. Import `standard.ordering` and
`standard.hashing` for the following functions. Use `ordering.compare(a, b)` for three-way
comparison, `ordering.min(a, b)`, `ordering.max(a, b)`, and
`ordering.clamp(value, low, high)` for selection, and `hashing.hash(value, state)`
for hashing. Proofs use `hashing.encoding(value)`. A method declared on
the carrier can use any of these names without changing these operations.

Storing a value in a `var`, an `own` parameter, a record field, a collection
element, or a return value requires ownership. A temporary such as a literal
or call result already provides an owned value. A field of a fresh owned
record can transfer its value directly. For a non-`Plain` place (a
variable, field, or element), write `own` to move the value or `copy` to
copy it.

```strat
fn collect_names(first: own String, second: own String) -> List[String] {
  var names: List[String] = []
  mut names.push(own first)
  mut names.push(own second)
  names
}

test "copy and move" {
  var first: List[Int64] = [1, 2]
  var second = copy first
  mut second.push(3)
  assert first == [1, 2] && second == [1, 2, 3]
  assert collect_names("Ada", second: "Grace") == ["Ada", "Grace"]
}
```

### Parameter modes

Every parameter has one of three modes, repeated at the call site for every
place passed:

| Parameter | Call site | Semantics |
|---|---|---|
| `items: List[Int64]` | `has_negative(items)` | Read-only view, zero copy |
| `items: mut List[Int64]` | `reset(mut items)` | Exclusive in-place mutation |
| `item: own String` | `keep(own item)` | Takes ownership from caller |

A read-only `List` parameter accepts a `List`, literal, or slice
(`numbers[1..]`, or `array[..]` for an `Array`). A `mut` parameter
accepts a slice (`mut numbers[1..]`, `mut array[..]`) when the function's
`modifies numbers[..]` contract guarantees its length does not change ([Chapter
4](#preconditions-postconditions-and-modifies)). A mode keyword applies to the
longest leading place: `mut config.servers.sort()` passes `config.servers` as
`mut`.

```strat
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
  assert has_negative(numbers) && !has_negative(numbers[2..])
  reset(mut numbers)
  assert numbers == [0, 0, 0]
}
```

### Views and mutable borrows

A read-only argument or a `let` binding copies a `Plain` value unless its type
contains an array. For example, reading an integer from a list leaves the list
free to change. A read of the list itself borrows its storage. Slices are
*views* of their owner. Write `view T` when returning a view from a function or
storing one in a record field or `var` (`view List[Int64]`, `view String`).

A record or list can own storage and carry views at the same time. A copy
owns its own storage and retains the dependencies of each copied view.
For example, copying a record with a `String` and a `view String` copies
the owned string and keeps the view tied to its original owner.

Two rules prevent use-after-free and dangling views:

1. **While a view is live (until its last use), its owner cannot be mutated or
   moved.**
2. **A view cannot outlive its owner.** A function can return a view only of
   values viewed by its parameters.

A `let` or `var` viewing a temporary (`let middle = make_list()[1..4]`) extends
the temporary's lifetime to the end of the block.

```strat
fn tail(items: List[Int64]) -> view List[Int64]
  requires items.length() > 0
{
  items[1..]
}

fn first_name(names: List[String]) -> Option[String] {
  match names.get(0) {
    Some(name) => Some(copy name)
    None => None
  }
}

test "views" {
  let items = [1, 2, 3, 4]
  assert items[1..3] == [2, 3]
  assert tail(items) == [2, 3, 4]
  assert first_name(["Ada", "Grace"]) == Some("Ada")
}
```

#### Returning mutable borrows

Methods that expose mutable access to a part return a *mutable borrow* `mut T`
or a wrapper such as `Option[mut T]` (for example, `Map.get_mut` or
`Map.get_or_insert`).

- **Using a mutable borrow:** mutate the result directly or bind it with `let`
  (such as `let Some(entry) = mut map.get_mut(key) else { return }`). The
  borrowed owner stays exclusively locked until the borrow's last use.
- **Sources:** callers must treat every eligible mutable input as a possible
  source of the result. A `views` clause narrows the sources. A method with
  `views self` can update a separate counter without keeping the counter
  borrowed through the result.
- **Restrictions:** a mutable borrow cannot be stored in a `var`, collection,
  or `mut` parameter, and cannot escape its owner.
- **Slice length:** a mutable borrow of a slice permits element changes.
  Reborrowing the slice or binding it in a pattern preserves its length.
  A function returning `mut List[T]` can return a slice. With an explicit
  `views self.items` clause, the mutable result must borrow the named
  field itself on every return. The caller inherits the field's original
  restrictions. The clause `views in self.items` instead selects borrows
  carried inside the field. Omit the clause to allow a mutable subrange.
  A shared result needs only a lifetime bound, so `views self.items`
  permits shared subranges. The `modifies` clause describes writes.
  An inner list in a slice of lists can grow.
- **Postconditions:** in `ensures`, `result` is the initial value of the
  borrowed place, `final(result)` is its value when the borrow ends, and `self`
  is the owner's state after the borrow ends.

```strat
type Item(name: String, count: UInt64)
type Shelf(items: List[Item])

fn Shelf.first_item(mut self) -> mut Item
  requires self.items.length() > 0
  ensures self.items.length() == old(self.items.length())
{
  mut self.items[0]
}

test "returning a mutable borrow" {
  var shelf = Shelf(items: [Item(name: "pen", count: 1)])
  let item = mut shelf.first_item()
  item.count = 5
  assert shelf.items[0].count == 5
}
```

### Moving out of places and `match own`

You may move a field out of a value or move out of a `mut` parameter with `own`,
provided it is reinitialized before use or return (`Option.take` uses this).

Patterns bind views of the scrutinee's fields by default. Write `match own`,
`if own x is ...`, or `let own ... else` to move fields out of an owned
scrutinee:

```strat
type Entry =
  | Empty
  | Named(name: String, count: UInt64)

fn into_name(entry: own Entry) -> Option[String] {
  match own entry {
    Empty => None
    Named(name, ..) => Some(own name)
  }
}

test "moving out of places and scrutinees" {
  var slot = Some("draft")
  assert mut slot.take() == Some("draft") && slot == None
  assert into_name(Entry.Named(name: "Ada", count: 1)) == Some("Ada")
  assert into_name(Entry.Empty) == None
}
```

## 3. Types, Invariants, and Pattern Matching

### Records and tuples

- **Records** have named fields. Construct a record by labeling every field in
  any order (`Rectangle(width: 30, height: 50)`); field expressions evaluate in
  source order. A bare variable matching a field name is shorthand for
  `name: name` (`Rectangle(width, height)`), and single-field records
  (newtypes) may omit the label (`UserId(7)`).
- **Updating and destructuring:** `frame with (width: 60)` produces a copy with
  updated fields. Each label names a direct field. To replace a nested field,
  write `mark with (point: mark.point with (x: 4))`. Dotted labels such as
  `point.x:` are no longer accepted. The base evaluates once before the
  replacements, which evaluate in source order. When grouping replacements
  into an inner update, bind effectful expressions in their original order.
  The pattern `let (width, height) = frame` destructures by field name.
- **Type constants and defaults:** a type can own named constants such as
  `Config.quiet`, or a conventional `default()` constructor (combine with
  `with`, as in `Config.default() with (verbose: true)`).
- **Tuples** group values by position. A pair such as `(2, true)` has
  type `(Int64, Bool)`. Tuple patterns require parentheses.
  `let (number, flag) = pair` binds the components in order. Use `_` to
  discard a component. A parenthesized pattern on a record selects fields
  by name.

To migrate a `tuple type` declaration with named fields or an invariant,
remove `tuple` and label the arguments and patterns. For positional data,
replace `core.Pair[A, B]`, `core.Indexed[B]` and `map.Entry[A, B]` with
`(A, B)`, `(UInt64, B)` and `(A, B)` respectively. Check the order of
same-typed components. A tuple has no field names to check for swaps.
Reflection sees a tuple as `Tuple`. A tree encoder writes it as a list,
which can change the format of stored data.

### Type invariants

A type's `invariant` is proven at construction, after each assignment, and when
a mutable borrow ends, and is assumed on every received value. To update
related fields together, use a `with` expression or a call taking multiple
`mut` arguments so the invariant is checked once on the combined result.

```strat
type Rectangle(width: UInt32, height: UInt32)

type Config(retries: UInt64, verbose: Bool)

fn Config.default() -> Config {
  Config(retries: 3, verbose: false)
}

let Config.quiet: Config = Config(retries: 0, verbose: false)

type UserId(number: UInt64)

type Span(start: UInt64, end: UInt64)
  invariant start <= end

type Percent(value: UInt8)
  invariant value <= 100

fn Percent.new(value: UInt8) -> Option[Percent] {
  if value <= 100 { Some(Percent(value)) } else { None }
}

fn Percent.complement(self) -> Percent {
  Percent(100 - self.value)
}

fn width(span: Span) -> UInt64 {
  let (start: low, end: high) = span
  high - low
}

test "records and invariants" {
  let frame = Rectangle(width: 30, height: 50)
  assert (frame with (width: 60)) == Rectangle(height: 50, width: 60)
  assert (Config.default() with (verbose: true)) == Config(retries: 3, verbose: true)
  assert Config.quiet.retries == 0
  assert UserId(7) == UserId(number: 7)
  assert width(Span(start: 2, end: 7)) == 5
  assert Percent.new(30).map(fn(p) { p.complement().value }) == Some(70)
  assert Percent.new(130).is_none()
}
```

### Methods

Methods are named `Type.method` in the type's module. A method taking `self`,
`mut self`, or `own self` is called with dot syntax (`frame.area()`) or
qualified (`Rectangle.area(frame)`). A method without `self` is an associated
function such as `Rectangle.square(10)`. Methods and member constants share one namespace on their type.

```strat
use standard.numbers.integers

type Rectangle(width: UInt32, height: UInt32)

fn Rectangle.square(size: UInt32) -> Rectangle {
  Rectangle(width: size, height: size)
}

fn Rectangle.area(self) -> UInt64 {
  let width: UInt64 = integers.from_integer(self.width)
  let height: UInt64 = integers.from_integer(self.height)
  width * height
}

fn Rectangle.rotate(mut self) {
  let width = self.width
  self.width = self.height
  self.height = width
}

test "methods" {
  var frame = Rectangle(width: 30, height: 50)
  assert frame.area() == 1500
  mut frame.rotate()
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

Strat has no null. The prelude defines `Option[Value]` (`Some(value)` / `None`)
and `Result[Value, Error]` (`Ok(value)` / `Err(error)`), whose variants are
written unqualified. Postfix `?` unwraps `Some`/`Ok` or returns `None`/`Err`
early from the enclosing function:

```strat
use standard.numbers.integers

type Expression =
  | Number(value: Int64)
  | indirect Sum(left: Expression, right: Expression)
  | indirect Product(left: Expression, right: Expression)

fn Expression.evaluate(self) -> Option[Int64] {
  match self {
    Number(value) => Some(value)
    Sum(left, right) => integers.checked_add(left.evaluate()?, right.evaluate()?)
    Product(left, right) => integers.checked_multiply(left.evaluate()?, right.evaluate()?)
  }
}

test "sum types and Option" {
  let tree = Expression.Sum(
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
| `low, high` | Tuple elements by position in a binding or loop |
| `http.ok`, `Config.quiet` | Constant, qualified by its module or type |
| `pattern if cond` | Pattern when guard holds |

- `match left, right` matches multiple scrutinees per arm. Every `match` must
  be exhaustive; unreachable arms warn.
- `value is pattern` evaluates to `Bool`, bringing pattern bindings into scope
  on the right of `&&` and `==>`, and inside the `if` or `while` body.
- `let pattern = value else { ... }` binds for the enclosing block; the `else`
  block must diverge (`return`, `break`, `continue`, or crash).
- Plain `let`, `var`, `for`, and lambda parameters require irrefutable patterns.

```strat
use standard.numbers.integers

fn classify(left: Int64, right: Int64) -> String {
  match left, right {
    0, 0 => "both zero"
    0, _ => "one zero"
    _, 0 => "one zero"
    x, y if x == y => "equal"
    _, _ => "different"
  }
}

fn first_long_word(words: List[String]) -> Option[UInt64] {
  if words.get(0) is Some(word) && word.length() > 3 {
    return Some(word.length())
  }
  None
}

fn double_first(numbers: List[Int64]) -> Option[Int64] {
  let Some(first) = numbers.get(0) else {
    return None
  }
  integers.checked_multiply(first, 2)
}

test "patterns, is, and let else" {
  assert classify(0, right: 4) == "one zero"
  assert classify(3, right: 3) == "equal"
  assert first_long_word(["strat", "go"]) == Some(5)
  assert double_first([21]) == Some(42) && double_first([]) == None
}
```

### Variant types and variant unions

Each variant of a sum also declares its own type (such as `Message.Move` or
`Option.Some[Int64]`), inheriting the sum's visibility, generic parameters, and
runtime layout. Each variant inherits the sum's invariants.

To constrain one variant, write an invariant after the variant list. An
`is` pattern binds the payload for the right side of the implication.

```strat
type Reading =
  | Percent(value: UInt8)
  | Missing
  invariant self is Percent(value) ==> value <= 100
```

The bound applies whether the constructor's expected type is `Reading` or
`Reading.Percent`. The implication holds for `Missing` because its premise
is false.

Inside a type definition or method, `Self` denotes the enclosing type
with its type arguments. In a method of `Event[T]`, `Self.Start` denotes
`Event.Start[T]`. A parameter, result or local binding can use this type
directly or in a type such as `Option[Self.Start]`. In an expression,
`Self.Move(x: 1, y: 2)` and `Self.Stop` construct variants of the enclosing
sum. A receiver restriction leaves the meaning of `Self` unchanged.

All variants share the sum's method namespace. A receiver annotation can
name the full owner (`self: Self` or `self: Message`), a variant
(`self: Self.Move` or `self: Message.Move`), a variant union
(`self: Self.Move | Message.Stop`) or a named refinement of any of these
types. The owner's type arguments must match exactly. Write the passing
mode before `self`, as in `mut self: Self.Move` or `own self: Self.Move`.
The compiler selects the method by name before checking the receiver
against its parameter type. A qualified call uses the sum's name, as in
`Message.at_origin(movement)`.

- **Widening and narrowing:** a variant widens freely to its sum type (except
  for `mut` parameters, which require the exact type). The type checker narrows
  a place where an `is` test, a `match` arm, or an assertion establishes its
  variant. Only a place that cannot be written narrows: a `let`, a read or
  `own` parameter, or a field path from one. Bind a `var` or a `mut` parameter
  with `let` before the test, or match it. A call narrows an argument when the
  callee declares `ensures result == (parameter is Variant)` or
  `ensures result ==> parameter is Variant`.
- **Variants and proofs:** the prover never narrows a type. When only a proof
  shows the variant, test for it and mark the other branch `unreachable`:
  `let Move(..) = message else { unreachable }`.
- **Variant unions:** `Message.Move | Message.Stop` accepts any of the listed
  variants of the same sum; a `match` on a union needs to cover only those
  variants.
- **Binding a variant:** `Move as movement` binds the whole value as
  `Message.Move`. Only a bare variant name can precede `as`. The pattern can
  nest inside another pattern, as in `Some(Move as movement)`. A match
  guard can use the binding, as in `Move as movement if movement.x > 0`.

```strat
type Message =
  | Move(x: Int64, y: Int64)
  | Stop
  | Pause

fn Message.at_origin(self: Self.Move) -> Bool {
  self.x == 0 && self.y == 0
}

fn coordinate(move: Message.Move) -> Int64 {
  move.x
}

fn read_x(message: Message.Move | Message.Stop) -> Int64 {
  if message is Stop { return 0 }
  coordinate(message)
}

fn should_stop(message: Message) -> Bool {
  match message {
    Move as movement => movement.at_origin()
    Stop | Pause => true
  }
}

test "variant types and unions" {
  let step = Message.Move(x: 4, y: 0)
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
or contract—while `mut` parameters require the exact refined type.

Named refinements share the method namespace of their carrier, the type
that remains after widening through all refinements and variants. Only the
carrier's defining module can declare its methods. Other modules can define
refinements of the carrier. For a refinement `Child` of `Base`, declare
`fn Base.read(self: Child)` and call it as `value.read()` or
`Base.read(value)`. A restriction also works with `mut self` and `own self`.
The compiler selects the method by name before checking the receiver.
Two refinements of the same carrier cannot overload a method.

```strat
type Positive: Int64
  invariant self > 0

type NonEmpty[T]: List[T]
  invariant !self.is_empty()

fn first(items: NonEmpty[Int64]) -> Int64 {
  items[0]
}

fn first_or_zero(items: List[Int64]) -> Int64 {
  if items.is_empty() { return 0 }
  first(items)
}

fn double_positive(value: Positive) -> Int64
  requires value <= Int64.maximum / 2
{
  value * 2
}

test "named refinements" {
  assert first_or_zero([9, 4]) == 9 && first_or_zero([]) == 0
  let positive: Positive = 7
  assert double_positive(positive) == 14
}
```

## 4. Contracts, Termination, and Testing

`strat check` proves contracts with Z3 in isolation: **a caller knows a callee
only by its signature, never its body.** Editing a function body never breaks
callers as long as its signature holds.

### Preconditions, postconditions, and `modifies`

- `requires P`: precondition proven at every call site.
- `ensures Q`: postcondition proven at every return; `result` names the return
  value, and `old(expr)` names an expression's entry value.
- Parameters can shadow `result` and `final` in a contract. Functions and
  theorems in the same module can shadow `old` and `identical`. Choose a
  different name when the contract needs the corresponding operator or value.
- A function or function type can list the places it may change through
  `mut` parameters in one or more `modifies` clauses. These places include
  `mut self` and proof fields. Without a list of modified places, the
  function may change any part of every `mut` parameter.
  The clauses `modifies self` and `modifies buffer[..]` mean the same as
  `modifies self, buffer[..]`. Both forms permit changes to the whole
  receiver and the elements of `buffer`. The length of `buffer` and every
  other parameter stay unchanged. A field path such as `self.count` permits
  changes only to that field and its contents. The function may still read
  unlisted places. Callers can keep views of those places live across the
  call and rely on their entry values in proofs. The compiler rejects
  duplicate or overlapping places even when they appear in separate clauses.

State what callers need in `ensures` rather than mirroring the body.

```strat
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

test "contracts and modifies" {
  assert quadruple(3) == 12
  var tally = Tally(count: 1, limit: 5)
  add_two_to(mut tally)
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
fn gcd(first: UInt64, second: UInt64) -> UInt64
  decreases second
{
  if second == 0 { first } else { gcd(second, first % second) }
}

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

fn count_popped(items: own List[UInt64]) -> UInt64
  ensures result == old(items.length())
{
  var remaining = own items
  var count: UInt64 = 0
  while mut remaining.try_pop() is Some(_)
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

### Testing, `todo`, and `debug.echo`

- `test "name" { ... }` defines a test in a production file or test file. `strat check`
  type-checks and proves tests like ordinary functions; tests calling panicking
  or diverging code declare `can panic` / `can run_forever`.
- A companion such as `json.tests.strat` can use private declarations in
  `json.strat`. It declares its own imports. Production code cannot see its
  declarations. The companion cannot add members or implementations to
  production types. An unpaired `.tests.strat` file defines a test-only
  module.
- `test group "name" { ... }` runs setup around its member tests. Its block can
  call functions, `provide` fakes and pass a function that contains tests. A
  member can use the variables and the capabilities that enclose it. Each member
  runs the setup again in its own process, so the members share no state. The
  group declares the capabilities of its setup in its own `can` clause.
- `assert condition` fails the test when false (only valid in tests and proofs);
  subsequent lines in the test may rely on the asserted fact.
- **Deterministic caching:** A test whose `can` names at most `panic` and
  `run_forever` receives no real OS capabilities and is cached until code it
  reaches changes. A test naming any other capability (`test "..." can time.now`)
  is *external*: it receives the real capability and is never cached.
  `strat test` runs every test with the same hash seed. `STRAT_SEED` sets
  another seed, as three comma-separated numbers below 2^61 - 1, and a result
  is reused only for the seed that produced it.
- **Commands:** `strat test [PATH...]`, `--match TEXT`, `--release`, `--verbose`.
  The report counts the passing tests and details each failing test.
  `--verbose` (`-v`) also lists the passing tests with their times.
  Default per-test time limit is 10 seconds (configurable under `[test]`).
- **`todo`** stands for an expression whose type the context supplies.
  A function signature gives `fn read() -> Int64 { todo }` its result type.
  An annotation makes `let x: Int64 = todo` valid. The compiler rejects
  `var x = todo` because the initializer must determine the variable's type.
  Use an empty record such as `type Database()` for a placeholder type.
  The `hole` lint of `strat-lint` reports the expected type and bindings in
  scope for a value, or the goal and assumptions for a proof.
  Tests reaching a `todo` report *incomplete*. A constant
  whose value reaches a `todo` behaves like a function with one: `strat run`
  and `strat build --dev` build the program, which stops at the `todo` only
  when it uses the constant. `strat build` rejects any program whose `main`
  reaches a `todo` (including inside a `proof` or `theorem`).
- **`debug.echo(text)`** of `standard.debug` prints a text with the source
  location of the call. It is a [sink](#sinks), so any function can call it.
  `debug.show(value)` gives the text of a value of any type:
  `debug.echo(debug.show(point))`. A test's report holds its echoes, and any
  other program writes them to standard error, a release build included. `main`
  can provide `debug.echo` to send them elsewhere.

## 5. Error Handling and Capabilities

### Recoverable errors with `Result`

Strat has no exceptions. Recoverable failures return `Result[Value, Error]`,
typically with a custom sum type for `Error`:

```strat
type SettingError =
  | MissingEquals(line: String)
  | BadNumber(name: String, text: String)

type Setting(name: String, value: UInt64)

fn parse_setting(line: String) -> Result[Setting, SettingError] {
  let parts = line.split_at_most("=", parts: 2)
  if parts.length() != 2 {
    return Err(SettingError.MissingEquals(copy line))
  }
  let name = parts[0].trim()
  let text = parts[1].trim()
  let value = UInt64.parse(text).map_error(fn(_) {
    SettingError.BadNumber(name: copy name, text: copy text)
  })?
  Ok(Setting(name: copy name, value))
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
`can panic`. Panics cannot be caught (catching could expose broken invariants)
and exit with status 101 plus a stack trace.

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
- A function without `can panic` is proved free of these failures, so every
  build omits its checks. A caller without `panic` that proves the bound of
  `can panic unless <bound>` runs the callee without its checks as well.
  `--skip-proofs` assumes that each proof holds: if one does not, the program's
  behavior is undefined.

```strat
fn largest(items: List[Int64]) -> Int64
  can panic
{
  items.maximum().expect("the list holds at least one item")
}

fn average(total: UInt64, count: UInt64) -> UInt64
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

A capability names one operation, such as `time.now`, or is a marker without
an operation, such as `run_forever`. A function declares the capabilities that
it needs with `can`, and each caller must have them too, up to `main`. A call of
an operation is an ordinary call: `time.now()`. `main` receives real runtime
implementations for its declared capabilities.

Functions and function types can declare several `can` clauses. Each `unless`
applies only to the preceding capability. For example, the following clauses
mean `can random.next, panic unless bound > 0`. The caller always needs
`random.next` and can omit `panic` when it proves `bound > 0`.

```text
can random.next
can panic unless bound > 0
```

Tests and test groups can also split their capability lists across `can` clauses.

A *capability set* such as `files.Read` abbreviates a list of capabilities. It
is transparent: `can files.Read` and `can` with every member of the set mean the
same. Declare a set for brevity, or only the operations that a function
performs. Only `panic` and `run_forever` are in scope everywhere. Import the
module of any other capability, as for a function.

Tests supply fakes via `provide time.Clock from clock { body }`. A set or a
parenthesized list, such as `(files.All, streams.Handles) from mut disk`,
evaluates the implementation once and borrows it once. Separate the
implementations with commas. An inner `provide` of one operation leaves the
others of an outer set in place. Only the selected operations determine the
required access and the capabilities the enclosing scope must supply through the
`can` clauses of their methods. Implementing `tasks.Run` on the same type does
not grant a method access to `tasks.Run`.

An operation can declare `can` as well. The caller of the operation supplies
that capability. The scope of the `provide` supplies a capability that the
implementing method declares, also where the operation declares it too. An
implementation with a `mut self` method cannot provide an operation that uses a
capability of its caller, because that capability could reach the implementation
again.

A `provide` block holds each implementation for the entire block. A named
implementation is borrowed for reading, `mut` borrows it exclusively, and
`own` transfers the value into the block. A temporary implementation also
retains every view and mutable borrow it holds. All implementations must be
safe to use together, even when a nested call uses them implicitly.

A capability method cannot return a view into its implementation or store
one in a caller's argument. This includes views the implementation holds.
The method can store an owned copy of an argument in the implementation.
It cannot retain a dependency on the argument there.

A capability method that omits `modifies` or `views` inherits the clause of the
operation that it implements. A clause of its own can only narrow the
operation's clause.

| Capability | Purpose | Test fake |
|---|---|---|
| `console.Write`, `console.Read`, `console.terminal` | Standard output and error, input, terminal | `console.CapturedConsole` |
| `files.Read`, `files.Write` | Reading and listing, writing files | `files.MemoryFiles` |
| `streams.Handles` | Using open OS handles | `files.MemoryFiles` (for files) |
| `network.Client`, `network.Server` | Outgoing/incoming network | `simulation.World` |
| `time.Read`, `time.sleep` | Wall/monotonic time, sleeping | `time.FixedClock`, `time.ManualClock` |
| `random.next` | OS randomness | `random.SeededRandom` |
| `environment.Read` | Env vars, cwd, platform | `environment.FixedEnvironment` |
| `processes.Run`, `processes.wait_signal` | Subprocesses, OS signals | `simulation.World` |
| `tasks.Run` | `concurrent` tasks ([Chapter 9](#9-concurrency)) | `tasks.SeededTasks` |
| `main_thread.Hold` | Keeping a task on the main thread ([Chapter 9](#the-main-thread)) | `tasks.SeededTasks` |
| `panic` | Crashing the process | None (uncatchable) |
| `run_forever` | Unproven termination | None |

The set `time.Clock` joins `time.Read` and `time.sleep`. The sets `console.All`,
`files.All`, `network.All` and `processes.All` hold every capability
of their module.

`simulation.World` deterministically simulates files, networking, processes,
and clocks from a seed. Standard input in tests is empty unless a
`CapturedConsole` supplies input.

```strat
use standard.console
use standard.files
use standard.time

fn archive(name: String) -> Result[UInt64, SystemError]
  can files.read_text, files.write_text, console.print_line
{
  let text = files.read_text(files.Path.new(name))?
  files.write_text(files.Path.new("${name}.bak"), contents: text)?
  console.print_line("archived ${name}")
  Ok(text.length())
}

fn stamp(message: String) -> String
  can time.now
{
  "${time.now().unix_seconds()} ${message}"
}

test "providing fakes" {
  var disk = files.MemoryFiles.new().with_text(files.Path.new("notes.txt"), contents: "hello")
  var screen = console.CapturedConsole.new(input: [])
  let size = provide files.All from mut disk, console.All from mut screen {
    archive("notes.txt")
  }
  assert size == Ok(5)
  assert disk.text(files.Path.new("notes.txt.bak")) == Some("hello")
  assert screen.captured_output() == "archived notes.txt\n"
  let clock = time.FixedClock(time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000))
  assert (provide time.Clock from clock { stamp("started") }) == "1700000000 started"
}
```

### Handles

A *handle* represents an OS resource (such as `FileReader` from
`files.open_read`) and requires `streams.Handles` to operate on. Handles are not
`Copyable` and are closed automatically on every exit path (closing never
fails):

```strat
use standard.files
use standard.streams

fn count_lines(name: String) -> Result[UInt64, SystemError]
  can files.open_read, streams.Handles, panic, run_forever
{
  var reader = files.open_read(files.Path.new(name))?
  var count: UInt64 = 0
  while mut reader.read_line()? is Some(_) {
    count += 1
  }
  Ok(count)
}

test "file handle" can panic, run_forever {
  var disk = files.MemoryFiles.new().with_text(files.Path.new("a.txt"), contents: "one\ntwo\n")
  let counted = provide (files.Read, streams.Handles) from mut disk {
    count_lines("a.txt")
  }
  assert counted == Ok(2)
}
```

### Custom and narrowing capabilities

`capability fn` declares an operation without a body, and
`capability Name = first, second` declares a set. A set can name other sets.

`capability fn Type.method(self) implements operation` defines the method of a
type that implements an operation. The receiver must have the full provider
type. An explicit annotation can name `Self` or the provider type. The
parameters after `self` or `mut self`, the result and the contract must
satisfy those of the operation. The method's `can` clause lists the
capabilities that the scope of the `provide` must supply. Declare the method in
the module that defines the type. A type can implement each capability once. To
implement a capability for a type from another module, define a local wrapper
type. A type provides a set when it implements every operation of the set.

A method that declares the operation that it implements delegates to the next
outer provider (narrowing, like `files.FilesWithin`). Capability methods return
once and cannot retain views. `main` receives runtime implementations of standard
capabilities only. A custom capability is provided in `main` or in a test.

```strat
capability fn count(item: String) -> UInt64
capability fn take(item: String) -> Bool
capability Inventory = count, take

type StockRoom(counts: Map[String, UInt64])

capability fn StockRoom.count(self, item: String) -> UInt64
  implements count
{
  self.counts.get(item).unwrap_or(0)
}

capability fn StockRoom.take(mut self, item: String) -> Bool
  implements take
{
  if self.counts.get(item) is Some(count) && count > 0 {
    self.counts[copy item] = count - 1
    true
  } else {
    false
  }
}

type ReadOnly()

capability fn ReadOnly.take(self, item: String) -> Bool
  implements take
{
  false
}

fn restock_report(item: String) -> String
  can Inventory
{
  if take(item) { "took ${item}" } else { "left: ${count(item)}" }
}

test "custom and narrowing capability" {
  var room = StockRoom(counts: ["apple": 2])
  assert (provide Inventory from mut room { restock_report("apple") }) == "took apple"
  assert (provide Inventory from mut room { provide take from ReadOnly() { restock_report("apple") } }) == "left: 1"
}
```

### Sinks

A *sink capability* is a write-only operation that any function can call, for
output that never affects a result, such as progress or tracing.
`sink capability fn` declares one, and `sink capability Name = first, second`
declares a set of sinks. A caller lists no sink in `can` and needs no grant for
one. Without a provider, a call does nothing, except that `debug.echo` has a
default implementation.

A sink returns `Unit`. It takes no `mut` parameter and no function with
effects, and `requires` is the only clause it can have. The method that
implements it cannot use `panic` or `run_forever`, not even under a condition.

Only `main` provides a sink, directly in its body: not in a lambda, a
concurrent task, a helper, or a test. The `provide` block takes ownership of the
implementation, which cannot hold a mutable borrow. No code can therefore
observe whether a sink has a provider or what it received. `main` supplies the
other capabilities that the implementation uses.

```strat
use standard.console

sink capability fn advance(activity: String, completed: UInt64, total: UInt64)
sink capability fn finish_stage()
sink capability Progress = advance, finish_stage

fn sum(numbers: List[Int64]) -> Int64
  can panic
{
  var total: Int64 = 0
  for index in 0..numbers.length() {
    advance("adding", completed: index, total: numbers.length())
    total += numbers[index]
  }
  finish_stage()
  total
}

type Printed(is_quiet: Bool)

capability fn Printed.advance(self, activity: String, completed: UInt64, total: UInt64)
  implements advance
  can console.print_error
{
  if !self.is_quiet { console.print_error("${activity} ${completed}/${total}") }
}

capability fn Printed.finish_stage(self)
  implements finish_stage
  can console.print_error
{
  if !self.is_quiet { console.print_error("done") }
}

fn main()
  can console.Write, panic
{
  provide Progress from Printed(is_quiet: false) {
    console.print_line("${sum([1, 2, 3])}")
  }
}

test "a sink without a provider does nothing" can panic {
  assert sum([1, 2, 3]) == 6
}
```

The program is checked for a provider whose methods can emit to that provider
again, which would not return (`prover.sink_cycle`). In a program with
concurrent tasks, a lock guards each implementation with a `mut self` method.
The tasks that call it must run under the scheduler in scope at its `provide`.
The order of the calls of concurrent tasks is unspecified.

Pass cheap values to a sink and let the implementation format them. Where
building a value is expensive, take a function such as `build: fn() -> Record`,
which no one calls without a provider. A constant is evaluated without
providers.

`standard.log` writes structured records to the sink `log.record`.
`log.information("started", fields: [])` needs no capability, and the program
writes records only if `main` provides the sink:
`provide log.record from log.ConsoleLog(minimum: log.Level.Information, format: log.Format.Json) { ... }`.

## 6. Packages, Modules, and Collections

### Modules, paths, and visibility

- Each production file defines one module. In package `geometry`,
  `root.strat` defines `geometry`, `measure.strat` defines `geometry.measure`,
  and `plane/line.strat` defines `geometry.plane.line`. Directories organize
  paths. A child module can exist without a parent source file. Define
  `main` in the package root. A standalone file is its own program.
- Define a type's methods, associated constants and capability
  implementations in the file that declares the type. Methods on variants
  and refinements belong to the carrier's file. A separate file can declare
  a refinement, but only the carrier's file can add methods.
- **Imports (`use`)** can appear anywhere at the top level and apply to the
  entire file. `strat-format` groups imports before the definitions in their
  original order. `use geometry.measure` introduces
  `measure` as a module name. `use geometry.measure as distance` introduces
  `distance` instead. In `distance.manhattan()`, the import takes precedence
  over a module-level value named `distance`. A bare `distance()` still calls
  the function. Local variables shadow imports. Two imports in one file
  cannot introduce the same name. Modules in a package may import cyclically.
- **Prelude:** built-in types, `Option`, `Result`, `List`, `Map`, `Set`,
  `String`, `ExitCode`, core bounds (`Comparable`, `Copyable`, `Plain`), and standard capabilities are always
  in scope and cannot be redefined. Other types and bounds (`core.Range`,
  `files.Path`, `binary.Encoder`, `text.FromTemplate`) are referenced through
  their module.

#### Visibility

| Keyword | Visible to |
|---|---|
| *(none)* | Defining file and its test companion |
| `internal` | Entire package |
| `public` | All packages |
| `public opaque` | All packages can name the type. Only its package can use ordinary field access, constructors and patterns |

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
  builds all child packages together and can configure `[test] time_limit = 10`
  and `[build] x86_64_level = "v2"` (`"v1"`..`"v4"`, default `"v3"`). On an
  older CPU the loader refuses the program with
  `CPU ISA level is lower than required`; build it with a lower level. Use
  `[paths]` in the project manifest to include packages outside the project
  directory (such as `lexer = "../toolchain/lexer"`).
- **Dependency cycles:** packages may depend on each other (each still lists
  its direct dependencies and grants); `strat-lint` warns on cycles formed
  solely by `[dependencies]`, allowing test-only back-edges through
  `[test-dependencies]`.

### Lists

`List[Element]` is a growable heap sequence. Empty literals require a type
annotation (`var names: List[String] = []`). Indexing (`numbers[1]`) and slices
(`numbers[1..3]`, `numbers[..2]`, `numbers[1..]`) are proven in bounds, or
panic out of bounds in code that declares `can panic`; `get` returns `Option`.

| Loop form | Behavior |
|---|---|
| `for item in items` | Read-only view per element |
| `for item in mut items` | In-place `mut` element (cannot change length) |
| `for item in own items` | Moves elements out of the list |
| `for item in make_items()` | Evaluates the call once and reads each element as in `for item in items` |
| `for item in own make_items()` | Moves elements out of the returned list |
| `for (index, item) in items.enumerate()` | Tuple of index and view |
| `for item in items.reversed()` | Reverse order |

A temporary list lives until the loop exits. A view into its storage cannot
escape the loop. To consume the result of a method call, bind it to a local
and use `for item in own items`, or write `for item in own (source.items())`.
In `own source.items()`, the `own` applies to the receiver.

`List` provides `map`, `filter`, `filter_map`, `flat_map`, `fold`, `find`,
`any`, and `all`. A callback passed to `map`/`filter` knows only that its
argument is an element of the collection (unless caller `requires` bounds
every element).

```strat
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

test "lists" {
  var numbers = [5, 3, 8]
  mut numbers.push(1)
  mut numbers.insert_at(0, item: 9)
  assert mut numbers.remove_at(1) == 5 && mut numbers.pop() == 1
  assert numbers.sorted() == [3, 8, 9] && numbers[1..] == [3, 8]
  assert [1, 2, 3, 4].filter(fn(n) { n % 2 == 0 }) == [2, 4]
  assert ["1", "x", "3"].filter_map(fn(t) { Int64.parse(t).ok() }) == [1, 3]
  let longest_word: UInt64 = ["ab", "cde"].fold(0, combine: fn(acc, w) {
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

- **String literals are static constants:** `let name = "Ada"` binds a view
  (zero allocation) and cannot be moved with `own`; pass `"Ada"` directly or
  `copy name` where an owned `String` is needed, or bind with `var`.
- **No `+` operator and no indexing:** build text with `"${...}"` interpolation
  or `mut text.push(...)` / `push_character`. `length()` is byte length; use
  `bytes()`, `characters()`, `graphemes()`, and `character_count()` for text
  units.
- **Escapes and raw strings:** `\n`, `\t`, `\r`, `\0`, `\\`, `\"`, `\${`,
  `\u{e9}`. Triple-quoted `"""..."""` raw strings ignore escapes and strip
  common leading indentation when multiline.
- **Parsing:** numeric types provide `parse` returning `Result`.

```strat
test "strings" {
  var text = "apples: "
  mut text.push("${3}")
  mut text.push_character(Character"!")
  assert text == "apples: 3!"
  let poem = """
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
interpolation type). Each interpolation follows the rules for an element
of `Template.interpolations`. When the element type is `String`, use
`${own name}` to move a string from a binding or `${copy name}` to keep it.
An element of type `view String` borrows the string.

```strat
use standard.html
use standard.regex

fn greeting_page(name: String) -> html.Html {
  html.Html"<p>Hello, ${html.text(name)}</p>"
}

test "tagged templates" {
  let word = regex.Regex"[a-z]+"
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
- **In-place updates:** `get_mut` returns `Option[mut Value]`, `get_or_insert`
  returns `mut Value`, and `update` mutates an entry through a callback.
- **Iteration** over a `Map` or `SortedMap` yields `(Key, Value)` pairs.
  `for (key, value) in map` borrows the entries. `for (key, value) in own map`
  consumes them. The first binding always receives the key, even if
  named `value`. Use `keys()` or `values()` to iterate one side.
- **Sets and other collections:** set literals use `[1, 2]` when a `Set` type
  is expected. `Map` and `Set` do not implement `Comparable`;
  compare two `Map`s with `has_equal_entries` and two `Set`s with
  `has_same_elements`. `standard.collections` also provides `Deque`, `Heap`,
  `SortedMap`, `SortedSet`, `BitSet`, and `LruCache`. Compare the elements of
  two `Deque`s with `has_same_elements`, and those of two `Heap`s through
  `to_sorted_list`, not with `==`.

```strat
use standard.collections

fn count_words(text: String) -> Map[String, UInt64]
  can panic
{
  var counts: Map[String, UInt64] = [:]
  for word in text.split_whitespace() {
    mut counts.update(copy word, default: 0, change: fn(count) { count += 1 })
  }
  counts
}

fn group_by_lowercase(words: List[String]) -> Map[String, List[String]] {
  var groups: Map[String, List[String]] = [:]
  for word in words {
    let key = word.to_lowercase()
    mut groups.get_or_insert(own key, default: []).push(copy word)
  }
  groups
}

test "maps, sets, and deque" can panic {
  assert count_words("the cat saw the dog").get("the") == Some(2)
  assert group_by_lowercase(["Ab", "ab"]).get("ab") == Some(["Ab", "ab"])
  var seen: Set[Int64] = [1, 2]
  mut seen.insert(3)
  mut seen.remove(1)
  assert seen.contains(3) && seen.length() == 2
  var queue: collections.Deque[String] = []
  mut queue.push_back("b")
  mut queue.push_front("a")
  assert mut queue.pop_front() == Some("a")
}
```

## 7. Generics and Bounds

### Generic functions and generic types

- **Type parameters** go in brackets with optional bounds
  (`[Element: Comparable + Copyable]`) and are monomorphized per instantiation.
  A type parameter shadows a module type of the same name in its scope.
  Explicit type arguments are written on types
  (`List[String].with_capacity(8)`), not on functions or methods. Calls to
  generic functions and methods infer their type arguments from the expected
  result type (such as a `let` type annotation) and the call arguments.
- Methods inherit the bounds of the type's parameters by position. For
  `Map[Key: Comparable, Value]`, a method on `Map[K, V]` can hash and compare a
  `K`. A method can add bounds. For example, `Map[K, V: Comparable]` also
  permits comparing `V`.

```strat
fn largest[Element: Comparable + Copyable](items: List[Element]) -> Option[Element] {
  var best: Option[Element] = None
  for item in items {
    if best is Some(current) && current >= item {
      continue
    }
    best = Some(copy item)
  }
  best
}

type Pair[Value](first: Value, second: Value)

fn Pair[Value: Comparable].larger(self) -> view Value {
  if self.first >= self.second { self.first } else { self.second }
}

test "generics" {
  assert largest([3, 9, 4]) == Some(9) && largest(["b", "c", "a"]) == Some("c")
  assert Pair(first: 3, second: 8).larger() == 8
}
```

### Structural operations and named methods

Strat infers `Comparable` for records, tuples, and sums from the types of their
runtime fields (including all variants of a sum).

A type can define its own order with a method `compare(self, other: Self) -> Ordering`,
as `math.BigInteger` does. The operators `<`, `<=`, `>`, and `>=` would compare
the fields of such a type, so the compiler rejects them. Write
`first.compare(second) == Ordering.Less`, and sort with
`numbers.sort_by(math.BigInteger.compare)`. Generic code such as `ordering.max`
still compares the fields.

Structural equality compares each field. Structural ordering compares fields
in declaration order and stops at the first difference. Sums compare variant
tags in declaration order before comparing fields of the same variant.
Equal values always compare as `Ordering.Equal` and hash identically. To sort
by a particular field, use `sort_by_key`.

`==` compares the runtime fields of every record, including the fields of an
opaque type, and no type can replace it. `Map` and `Set` do not implement
`Comparable`; use `Map.has_equal_entries` and `Set.has_same_elements` to
compare them by logical contents.

Some types of the standard library have several representations of one value.
For them, `==` compares the representations, and a method compares the values:

| Type | Fields that differ for one value | Comparison of the values |
|---|---|---|
| `math.Decimal` | The scale: `1.0` and `1.00` | `is_same_number`, `compare` |
| `math.BigInteger` | None, so `==` compares the numbers. The order of the fields is not the order of the numbers | `compare` |
| `collections.Deque` | The split into two halves | `has_same_elements` |
| `collections.Heap` | The arrangement of the elements | `==` on the lists of `to_sorted_list`, for two heaps with the same order |

Do not use `<`, `sort`, or `SortedMap` on `Decimal` or `BigInteger` where the
numerical order matters. Pass `compare` to `sort_by` instead.
A `Decimal`, a `Deque`, or a `Heap` is a poor key of a map, because two keys with
the same value can be unequal.

Method lookup uses the carrier type’s namespace. Bounds constrain type
arguments and never add methods. For example, import `standard.numbers.signed`
and call `signed.absolute(x)` for a signed integer. For a floating-point
value, import `standard.numbers.float_math` and call `float_math.absolute(x)`.
Defining a method named `equal` leaves the meaning of `==` unchanged.

String interpolation accepts `String` and primitive values. Custom types
format themselves through ordinary methods.

### Standard bounds and operators

| Bound | Operations | How a type satisfies the bound |
|---|---|---|
| `Comparable` | `==`, `!=`, `<`, `<=`, `>`, `>=`, `compare`, `max`, `min`, `clamp`, `hash`, proof-only `encoding`, map keys and set elements | Structural equality, ordering, and hashing |
| `Decomposable` | Inspect a value with `reflect` | Each runtime field, each element of a tuple or an array, or the base of a refinement, is decomposable |
| `Constructible` | Initialize fields, elements or a base with `construct` | Each field, each element, or the base, is constructible and construction can check the invariants |

Arithmetic operators (`+`, `-`, `*`, `/`, `%`, compound assignments, and unary
`-`) apply to numeric types (`Int8`–`Int64`, `UInt8`–`UInt64`, `Float32`,
`Float64`, `Integer`, and type parameters bounded by `FixedWidthInteger`,
`SignedInteger`, `UnsignedInteger`, or `FloatingPoint`).

The bound `simd.Lane` of `standard.simd` holds for the ten fixed-width numeric
types, `Int8`–`Int64`, `UInt8`–`UInt64`, `Float32`, and `Float64`. Each of the
four numeric bounds implies `simd.Lane`. `sizeof` accepts a type parameter
with any of the five.

`simd.Vector128[Element]` holds 16 bytes of lanes, so it has
`16 / sizeof(Element)` of them. An operation applies to each lane, and its
bound says which elements have it: integers wrap, unsigned integers shift, and
floats add and multiply. A comparison returns a `simd.Mask128[Element]`, which
holds a `Bool` for each lane. `bits` returns the mask as an integer with the
first lane in the lowest bit, and `select` takes each lane from one of two
vectors. `lane(index)` reads one lane of a vector.

`compare_ieee_equal` and `compare_ieee_less` compare lanes of floats as IEEE 754
does, so a NaN is neither equal to a number nor less than one. `minimum` returns
the lane of `other` where it is less than the lane of `self`, and `maximum`
returns it where the lane of `self` is less. Each returns the lane of `self`
otherwise: beside a NaN, and between two zeros.

```strat
use standard.simd

fn find_tag(tags: List[UInt8], offset: UInt64, tag: UInt8) -> UInt64
  requires offset + 16 <= tags.length()
  ensures forall i in 0..16 => (((result >> i) & 1) == 1) == (tags[offset + i] == tag)
{
  simd.Vector128.load(tags, offset).compare_equal(simd.Vector128.splat(tag)).bits()
}
```

The compiler infers `Copyable`, `Plain`, and `Storable` from runtime fields.

Reflection visits the runtime fields of opaque types across package boundaries.
Opacity does not keep field names or values secret. Reflected construction
checks the declared runtime invariants in every package.

A named refinement has an arm of its own, `Refinement(base)`. Neither the arm of
its base nor the arm of a union selects it. `base.Type` is the type that the
refinement refines, and `base.get(value)` widens a value to it. `construct`
initializes the base, checks the runtime invariant, and yields `None` when the
invariant fails. The base of a refinement of a refinement is the inner
refinement, so each layer checks its own invariant. A type that only names a
variant union is a refinement of that union without an invariant.

```strat
type Percent: UInt8
  invariant self <= 100

fn describe[T: Decomposable](value: T) -> String {
  reflect T {
    UInt8 => "${value}"
    Refinement(base) => "${T.name} ${describe(base.get(value))}"
    _ => "other"
  }
}

fn percent(value: UInt8) -> Option[Percent] {
  reflect Percent {
    Refinement(base) => construct Percent { base = value }
  }
}

test "a refinement is reflected through its base" {
  let half: Percent = 50
  assert describe(half) == "Percent 50"
  assert percent(100) is Some(_) && percent(101) is None
}
```

A `reflect` over a type parameter that covers every shape without `_` needs the
`Refinement` arm. A numeric bound such as `SignedInteger` excludes refinements.

A type parameter without a bound can also be a type that `reflect` has no arm
for, such as a function, so its `reflect` needs `_`.
`Tuple(elements)` iterates the elements as `Record(fields)` iterates fields.
In `Array(elements)`, `elements.Type` is the element type,
`elements.length()` is the length, and `elements.get(value)` views the array as a
list.

```strat
fn count_numbers[Value](value: Value) -> UInt64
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
  let row: Array[Int64, 3] = [4, 5, 6]
  assert count_numbers((1, "two", 3)) == 2
  assert count_numbers((row, 7)) == 4
}
```

`construct` initializes a tuple or an array in a loop over its elements. The
initializer runs once for each element, in order. An array's `element.index` is
its position.

```strat
fn parse_all[Value: Constructible](words: List[String]) -> Option[Value]
  views nothing
{
  reflect Value {
    Array(elements) => construct Value {
      for element in elements { element = parse_word(words.get(element.index)?)? }
    }
    _ => None
  }
}

fn parse_word[Value: Constructible](word: String) -> Option[Value]
  views nothing
{
  reflect Value {
    Int64 => Int64.parse(word).ok()
    _ => None
  }
}

test "an array is constructed from its elements" {
  let point: Option[Array[Int64, 2]] = parse_all(["3", "-4"])
  let short: Option[Array[Int64, 2]] = parse_all(["3"])
  assert point is Some(values) && values[0] == 3 && values[1] == -4
  assert short is None
}
```

Codecs write a refinement as its base and check its invariant when they read it.
Binary, JSON, and TOML codecs use reflection. They visit record fields in
declaration order. A binary sum tag is a variant index. A tree format uses
the variant name. A binary array has no count, because its type fixes the
length. A tree format writes a tuple or an array as a list, and rejects a list of
another length. JSON and TOML readers interpret a missing `Option` field
as `None`. Construction rejects proof fields and specification-only
invariants. A failed runtime invariant yields a decoding error.

```strat
use standard.json

type Account(owner: String, balance: Int64)
  invariant balance >= 0

type Cents(amount: Int64)

fn Cents.add(self, other: Cents) -> Cents
  can panic unless Int64.minimum <= self.amount + other.amount && self.amount + other.amount <= Int64.maximum
{
  Cents(self.amount + other.amount)
}

test "JSON checks the account invariant" {
  let account = Account(owner: "Ada", balance: 10)
  assert json.encode(account) is Ok(text) && {
    let decoded: Result[Account, json.Error] = json.decode(text)
    decoded == Ok(own account)
  }
  let overdrawn: Result[Account, json.Error] = json.decode("""{"owner": "Ada", "balance": -5}""")
  assert overdrawn.is_err()
}

test "cent amounts support addition and structural ordering" {
  assert Cents(250).add(Cents(100)) == Cents(350) && Cents(1) < Cents(2)
}
```

## 8. Lambdas and Function Types

### Lambdas and function types

- `fn(x) { expr }` writes a lambda.
- Parameter types flow outside-in from the call site; standalone lambdas must
  annotate parameters (`let halve = fn(x: Int64) { x / 2 }`). Return types are
  inferred from the body.
- A repeatable function can satisfy a `fn once` parameter. Invoking a
  `fn once` value consumes it. The value is neither `Plain` nor
  `Copyable`. Pass an existing one-shot value with `own` when forwarding
  it to an owner. A borrowed one-shot function cannot be invoked.
- Write `fn() own item { own item }` to transfer an item into a closure.
  Creation acquires the binding like an `own` argument. An owned
  capture makes the closure one-shot unless a repeatable function type
  is expected. Discarding a one-shot closure drops its owned captures.
  Invocation transfers them to the body, which can return an owned value
  or a view it carries. A view into the capture's own storage cannot escape.
  List owned bindings before `modifies`.
- A repeatable function type lets the closure retain its owned fields
  between calls. For example, `let length: fn() -> UInt64 = fn() own text { text.length() }`
  keeps the string until the owner drops the closure. An invocation
  can read those fields and update a captured `var`. The latter requires
  `modifies captures`. A call cannot move out of a private field or
  return a view into its storage.
- Both function types have unique ownership. Neither satisfies `Plain`
  or `Copyable`. Passing a repeatable function to a read parameter
  borrows it. Move it with `own` to transfer ownership. Converting a
  repeatable binding to a one-shot callback borrows the owner through
  invocation or discard. To transfer ownership instead, use a one-shot
  lambda with an explicit `own` capture.
- A closure can outlive the call that created it when it owns
  every runtime capture. A view carried by an owned capture still
  borrows its original referent. Returning a capturing closure allocates
  its environment once. A loop that retains jobs across iterations
  allocates a distinct environment for each live job. A scoped job
  whose storage can be reused needs no heap allocation for its environment.
- Other captures are **read-only** unless the lambda lists them in `modifies`, as in
  `fn(item) modifies total { total += item }`. A lambda can split its list
  of modified captures across several `modifies` clauses. The function type
  records this effect with `modifies captures`. Calling an alias has the same
  effect. Concurrent calls must have compatible accesses to their captures.
  Invoking a callback can modify its environment while leaving the callback
  binding unchanged. A lambda that forwards such a callback through an
  alias or a record needs the same permission as one that calls it directly.
  Each enclosing lambda must also have permission to modify the capture.
  A lambda cannot write a place while another capture holds a live view
  of it, including a view carried by another function. A lambda parameter
  may be `mut` when the expected function type allows it.
- A read-only capture borrows only the fields that the lambda's body reads. The
  other fields of the variable can be moved or mutated while the lambda is in
  use, as `Readings.trim` does below. Reading an element borrows its whole
  collection, and matching a value borrows the whole value. A read-only
  capture of a view variable keeps its binding borrowed through the last
  use of the closure. To let a closure observe a reassignment, list the
  variable in `modifies`.
- A result can borrow the callback's captures. A live view prevents
  mutation of its source. A live mutable borrow excludes other accesses.
  Two callback parameters can refer to the same captures. After the last
  use of a result, the callback can use those resources again.
  An explicit `views` clause on a function type limits the result to the
  listed inputs and static storage. Use `views nothing` when results
  must remain independent of both arguments and captures.
- Capabilities are inferred from the lambda body. `return` and `?` exit the
  lambda, not the enclosing function; `break`/`continue` cannot target outer
  loops.
- Clauses on function types go inside parentheses; a function type with no
  `can` accepts only pure terminating functions. Named functions pass as
  values wherever their signature fits.
- A function type may name its parameters, as in `fn(index: UInt64) -> Bool`.
  Its clauses refer to parameters by name, and the names are not part of the
  type.

| Function type | Accepts |
|---|---|
| `fn(Int64) -> Int64` | Pure, terminating function |
| `(fn(String) can console.Write)` | Function that can write to the console |
| `(fn(String) can run_forever)` | Potentially diverging function |
| `(fn(Item) can Granted)` | Callback with polymorphic capabilities |
| `(fn(Item) modifies captures)` | Callback that may modify the variables it captured |
| `(fn(Int64) -> Bool cost time O(1))` | Constant-time predicate |
| `(fn(x: E) -> Out requires P ensures Q)` | Callback with contract clauses |

```strat
type Readings(values: List[Int64], limit: Int64)

fn Readings.trim(mut self) {
  mut self.values.retain(fn(value) { value < self.limit })
}

test "a lambda reads one field while the call mutates another" {
  var readings = Readings(values: [5, 1, 9, 2], limit: 5)
  mut readings.trim()
  assert readings.values == [1, 2]
}
```

### Storable closures

Use `fn once storable() -> String` for a job that a channel can retain.
For example, a function with that return type can return
`fn() own text { own text }` for an owned string. The receiver owns the
job. Calling it consumes the job and returns the string. Discarding the
job releases the string.

Use `fn storable() -> UInt64` for a repeatable handler. The binding
`let length: fn storable() -> UInt64 = fn() own text { text.length() }`
keeps the string for repeated calls. Two tasks can invoke the handler
through separate views of a `tasks.Shared` value. A shared view cannot
invoke a one-shot job. To run a job from a cell, take it from an
`Option` inside `Cell.update` and invoke it after the update returns.

Both types satisfy `Storable`. Each runtime capture needs an explicit
`own` and must itself satisfy `Storable`. This includes scalar captures
and generic parameters. A record containing a view fails the bound.
A storable closure cannot declare `modifies captures`. Pass mutable
state as a `mut` argument or capture a synchronized handle. The usual
rules for result views, capabilities and contracts apply at invocation.

A qualified expected type or an unresolved `T: Storable` argument
can qualify a fresh lambda or a named function. The bound alone leaves
the usual multiplicity inference in place. Write the repeatable type
explicitly when the lambda owns captures and needs to run repeatedly.
An ordinary binding stays ordinary even if its initializer captures
nothing. Moving a qualified owner into an ordinary binding forgets the
guarantee. Mutable slots require matching types. To turn a repeatable
owner into a storable one-shot job, wrap it in `fn() own read { read() }`.

A qualified closure with runtime captures allocates one environment
at construction, even for a scoped call. A named function or a
captureless lambda needs none. Moving or invoking a job allocates no
additional environment. A queue can still allocate space for messages.
A job that captures a handle to its own cell or channel can create a
reference cycle. Take the job or drain the queue to break the cycle
before dropping the last external handle.

### Capability parameters and callback contracts

- **`[capability Granted]`** declares a capability parameter among the generic
  parameters. `can Granted` in a callback's type instantiates it with the
  callback's effects, and every `Granted` in the same signature refers to the
  same set. Each callback type can name at most one capability parameter
  across all its `can` clauses. A capability parameter must occur in a callback
  type. It shadows a definition of the same name in the signature and the
  body. Because `run_forever` is a capability, higher-order functions get
  *polymorphic termination* automatically.
- **Callback contracts:** a function-typed parameter can declare `requires` and
  `ensures`, and the enclosing function's `ensures` can reference a callback's
  postcondition relation via `callback.ensures(input, output)` (use a direct
  call `callback(input)` in specifications only when `callback` is pure).
  Lambdas have no explicit contract clauses; their body is their contract.
- **Conditional capabilities** survive an inferred binding. If `half` declares
  `can panic unless x > 0`, then `let halve = half` lets you call `halve(5)`
  without `panic`. A callback parameter or function result can state the same
  guarantee as `(fn(x: Int64) -> Int64 can panic unless x > 0)`. The supplied
  function must exclude `panic` whenever the declared guard holds under the
  callback's preconditions. A callback that omits `panic` must exclude it on
  every permitted input. For example, `values.map(half)` needs no `panic`
  when the caller proves that every element is positive. Widening the type
  to `(fn(Int64) -> Int64 can panic)` drops the guarantee.
- **Returning and storing functions:** a function value carries the dependencies
  of its captures. You can store it, pass it as `own`, or return it as long as
  the environment and its borrowed bindings remain live. Moving a function
  or copying a repeatable function preserves
  these dependencies. A return clause `views in callback` permits the result
  to carry the dependencies of `callback`. Returning a lambda that captures
  a local whose lifetime ends at return is invalid.

```strat
use standard.console

fn visit_all[Item, capability Granted](items: List[Item], visit: (fn(Item) can Granted))
  can Granted
{
  for item in items { visit(item) }
}

fn pick[capability Granted](
  items: List[UInt8],
  choose: (fn(count: UInt64) -> UInt64 can Granted requires count > 0 ensures result < count),
) -> UInt8
  can Granted
  requires items.length() > 0
{
  items[choose(items.length())]
}

fn mapped[capability Granted](value: Option[Int64], transform: (fn(Int64) -> Int64 can Granted)) -> Option[Int64]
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
  provide console.Write from mut screen {
    visit_all(["a", "b"], visit: fn(name) { console.print_line(name) })
  }
  assert screen.captured_output() == "a\nb\n"
  assert pick([1, 2, 3], choose: fn(count) { count - 1 }) == 3
  assert mapped(Some(4), transform: fn(inner) { inner / 2 }) == Some(2)
}
```

## 9. Concurrency

`concurrent { ... }` runs each statement in the block as a task and joins at
block exit, leaving any `let` bindings in scope afterward; `concurrent for`
runs each iteration as a task. Both require the set `tasks.Run` (declared
with `can tasks.Run` or supplied via `provide`, as with `tasks.SeededTasks` in
tests) and enforce the ownership rules of [Chapter 2](#2-ownership-and-views)
to prevent data races.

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
  use `run_forever`), `Cell` (synchronized value; terminates), `Shared` (value
  that every copy views and none changes; copying it takes constant time), `Counter`
  (atomic-like counter; terminates), `Limiter` (concurrency cap), and `Pool`
  (resource reuse).
- **Shared mutable capabilities:** where `tasks.Run` is in scope, or may be through
  a capability parameter, a provider with a `mut self` method serializes its
  calls with a lock. Its operations must take no effectful callback, alone or
  inside another value, which prevents deadlock. If only the body of `provide`
  provides `tasks.Run`, the provider is rejected. A read-only provider needs no
  lock.

```strat
use standard.files
use standard.tasks

fn same_contents(first: String, second: String) -> Result[Bool, SystemError]
  can tasks.Run, files.read_text
{
  concurrent {
    let one = files.read_text(files.Path.new(first))?
    let two = files.read_text(files.Path.new(second))?
  }
  Ok(one == two)
}

fn produce_and_consume() -> List[Int64]
  can tasks.Run, run_forever
{
  let channel: tasks.Channel[Int64] = tasks.Channel.new(capacity: 0)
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

test "concurrent reads and channels" can panic, run_forever {
  var disk = files.MemoryFiles.new()
    .with_text(files.Path.new("a"), contents: "abc")
    .with_text(files.Path.new("b"), contents: "de")
  assert (provide files.Read from mut disk, tasks.Run from tasks.SeededTasks.new(1) { same_contents("a", second: "b") }) == Ok(false)
  assert (provide tasks.Run from tasks.SeededTasks.new(7) { produce_and_consume() }) == [1, 2, 3]
}
```

### The main thread

A task can continue on another thread after each suspension. Some libraries
require the thread that started `main`: windows and events on macOS, and SDL or
GLFW, which use them. `main_thread.hold` runs its work on that thread and keeps
it there, also after the work sleeps, receives, or joins a `concurrent` block:

```strat
use standard.main_thread
use standard.tasks

fn draw_until_closed(events: tasks.Channel[String]) -> List[String]
  can main_thread.Hold, tasks.Run, run_forever
{
  main_thread.hold(fn() {
    var drawn: List[String] = []
    while events.receive() is Some(event) {
      if event == "close" { break }
      mut drawn.push(own event)
    }
    drawn
  })
}

test "a window draws each event until it closes" can panic, run_forever {
  let events: tasks.Channel[String] = tasks.Channel.new(capacity: 3)
  let drawn = provide (tasks.Run, main_thread.Hold) from tasks.SeededTasks.new(1) {
    for event in ["key", "mouse", "close"] {
      let _ = events.send(copy event)
    }
    draw_until_closed(events)
  }
  assert drawn == ["key", "mouse"]
}
```

- No other task runs on the main thread during a hold. Branches of a
  `concurrent` block inside it run on other threads, so they must not call
  functions that need the main thread. The compiler does not check this.
- A hold takes no thread from the other tasks: as many of them run at once as
  without it, and the holder runs beside them.
- A task can ask at any time. It waits until the task that runs on the main
  thread suspends, and until another holder is done.
- A branch that calls `main_thread.hold` while its parent holds the main thread
  deadlocks, because the parent waits for the branch; return the result from the
  branch, and let the parent call the function that needs the thread.
  `tasks.SeededTasks` reports this deadlock.
- Poll for events, as with `nextEventMatchingMask` or `SDL_PollEvent`. A loop
  inside C, such as `NSApplication run`, returns to Strat only in callbacks,
  which cannot use tasks.
- An OpenGL context is current for one thread, on every system. Make it current
  and draw within one hold.

## 10. Proof Engineering and Cost Bounds

### Specifications

Clauses, invariants, and proofs use Strat's specification language.
In specifications, the built-in functions `log`, `power`, and `potential` take
precedence over module declarations. Local bindings still take precedence
over these functions except in the callee position of a cost bound.
Executable code resolves these names as ordinary values.

| Form | Meaning |
|---|---|
| `forall i in 0..n => P(i)` | Universal quantifier over a range or collection (also executable in code) |
| `exists x in xs => P(x)` | Existential quantifier over a range or collection (also executable in code) |
| `forall x: Int64 => P(x)` | Universal quantifier over a type (specifications only) |
| `A ==> B` | Logical implication |
| `old(expr)` | Entry value of `expr` in `ensures` and `cost` |
| `identical(a, b)` | Value identity for any type |
| `xs.model()` | Mathematical `Sequence`, `FiniteSet`, or `FiniteMap` view of a collection |

A quantifier in code evaluates its collection once, before the first element.

Collection equality agrees with equality of the models. A `Sequence` compares
elements in order. A `FiniteSet` compares elements regardless of order. A
`FiniteMap` compares both keys and mapped values regardless of insertion order.
Use `identical` when a proof needs identity instead of logical equality.

Arithmetic in specifications uses exact `Integer` (no overflow, mixed integer
comparisons allowed). Only `proof fn` declarations and pure terminating
functions (or capability-polymorphic functions given a pure callback) may appear
in specifications.

### Proof functions

A `proof fn` is a specification-only function that is never compiled. Its body
is a specification (with exact `Integer` arithmetic, type-domain quantifiers,
and proof-only types such as `Integer`, `Sequence`, `FiniteSet`, and
`FiniteMap`). A `proof fn` can be called or used as a value only in
specifications and proofs.

| Declaration | Compiled | Body | Use for |
|---|---|---|---|
| Pure `fn` | Yes | Runtime code | Computations called at runtime and in specifications |
| `proof fn` | No | Specification | Specification predicates, mathematical helpers over runtime or proof-only types, and specification methods such as `model` |
| `theorem` | No | Proof | Lemmas that establish an `ensures` postcondition from `requires` preconditions, including proofs by induction |

A `proof fn` may accept and return runtime types, proof-only types, or both.
Plain `fn` declarations, `let` constants, and `type` fields cannot mention
proof-only types, and runtime code cannot call a `proof fn` or use one as a
value.

A method declared with `proof fn` can describe a type's mathematical model.
The `model` method below exposes the counter's value as an `Integer` in
contracts.

```strat
type BoundedCounter(value: UInt64, limit: UInt64)
  invariant self.value <= self.limit

proof fn BoundedCounter.model(self) -> Integer
  ensures result == self.value
{
  self.value
}

proof fn is_sorted(items: List[Int64]) -> Bool
  ensures result == (forall index in 0..items.length() =>
    index == 0 || items[index - 1] <= items[index])
{
  forall index in 0..items.length() =>
    index == 0 || items[index - 1] <= items[index]
}

fn BoundedCounter.increment(mut self)
  requires self.value < self.limit
  ensures self.model() == old(self.model()) + 1
{
  self.value += 1
}

fn ordered_pair(first: Int64, second: Int64) -> List[Int64]
  ensures is_sorted(result)
{
  if first <= second {
    [first, second]
  } else {
    [second, first]
  }
}

test "proof functions" {
  var counter = BoundedCounter(value: 0, limit: 3)
  mut counter.increment()
  assert counter.value == 1
  assert ordered_pair(5, 2) == [2, 5]
}
```

### Cost bounds

A `cost` clause proves resource bounds from the body and callees' `cost`
clauses (any function called from a cost-bounded function must also state a
`cost` clause). Bounds may use parameters, fields, pure methods, `log(n)`
(smallest integer >= log₂(n + 1), with `log(0) == 0`), `power(base, exp)`,
`potential(value)`, and `time(callback)`.

An operation on a type parameter can have a variable cost. In a cost bound,
`Comparable[Element].time` bounds the time for one structural equality,
ordering, or hash operation. For example, a linear search has time bound
`O(items.length() * Comparable[Element].time)`. The caller can omit the
comparison factor when the element type has constant-time comparison.

`Copyable[T].time` bounds the time for one copy. Each bound also supports
`allocations` and `allocated_bytes` for the corresponding resource. A
callback parameter uses `time(visit)`, `allocations(visit)`, or
`allocated_bytes(visit)`.

A function's `cost` clause reads state as its `ensures` clauses do: a `mut`
parameter names its value at return, and `old(...)` names its value at entry.
A function that advances a `mut` cursor can bound its cost by how far it
advanced, as `Reader.skip_digits` does below, and each call is charged with
its arguments' values after the call.

| Clause | Guarantee |
|---|---|
| `cost time O(f)` | At most `c * f + d` steps for constants `c`, `d` |
| `cost allocations == 0` | Zero heap allocations |
| `cost allocated_bytes <= n` | At most `n` bytes allocated |
| `cost calls(visit) == items.length()` | Exact callback invocation count |
| `cost calls(visit, weight: fn(call) { call.entry.child }) <= size - 1` | Upper bound on the sum of child sizes |
| `cost amortized time O(1)` | Amortized bound on a type declaring `cost potential` (such as `List.push`), or a function with a `mut`/`own` parameter of such a type |

Allocations are counted in the source, for the values of the program: an owned
text literal that is not empty is one allocation, and a literal that is only
read is none. The same holds for the reflected name of a type or a member. The
records that a scheduler keeps for its tasks are not counted.

A weighted invocation count sums an integer expression over calls to a
callback. The verifier proves the expression nonnegative at each invocation.
The parameter names come from the callback type. For a parameter named
`inner`, use `call.entry.inner` for the input and `call.exit.inner` for
the value at return. An `own` parameter has only an entry value.
Use `call.result` for the return value, including an error result.
The weight can be zero. Every invocation still contributes one to
`calls(visit)`. The compiler erases the weight and its argument.

A function can separate local time from delegated time. For example,
`cost time O(1) + total_time(visit)` bounds local work by a constant.
Each invocation of `visit` contributes its inclusive time once. A second
`+ total_time(other)` accounts for a second parameter. The same function
can occupy both positions. A wrapper can forward a parameter and its
time to another combinator.

For recursive calls, pair the local time bound with an invocation count
and a weighted count. If the recursive bound is `A * child + B`, two
calls whose child sizes sum to at most `size - 1` contribute at most
`A * (size - 1) + 2 * B`. The prover keeps the recursive coefficient
and charges the additive constant for each call. The
[recursive traversal](integration-tests/prover/cost/delegated_recursive_siblings.strat)
uses this rule.

A function type can require several cost bounds. The argument must imply
each bound on the same resource. For example, `cost allocations == 1`
implies `cost allocations <= 2`, and either implies `cost allocations O(1)`.
The argument may guarantee additional bounds.

A callback parameter can state a cost in terms of its own arguments,
its result, and enclosing parameters. For example,
`(fn(inner: mut Cursor) cost time O(old(inner.remaining) - inner.remaining))`
charges each invocation for the input it consumes. The prover checks the
bound when you supply a named function, a lambda, or another callback.
Use `time(visit)` when one uniform bound suffices for every call.
Function types outside a parameter declaration require literal bounds.
When you use a higher-order function as a value, its type must preserve
the cost guarantees its callbacks need.

A callback of type `(fn(mut Meter) cost amortized time O(1))` can spend
potential stored in the meter. A plain time bound satisfies the corresponding
amortized requirement. An amortized bound alone cannot satisfy a plain
requirement. Named functions and lambdas use the same accounting. The
prover adds the potential of mutable and owned inputs to the budget and
charges the potential of mutable outputs and the returned value at exit.

Mutually recursive functions can use a final integer literal in `decreases`
to distinguish phases of a traversal. For example, a parser with
`decreases remaining, 1` can call a parser with `decreases remaining, 0`
before consuming a token. For amortized time bounds, the prover adds the
phase to the function's constant budget and charges the callee's phase at
each recursive call. The call back to phase 1 must pay for the increase,
for example by consuming a token and spending its potential.

Without a loop `cost` clause, the prover multiplies the loop's iteration bound
by a single-iteration bound. Add a loop `cost` clause (stating cumulative cost
so far, verified on entry, per iteration, and on exit) when that estimate is
too loose (such as halving loops) or varies per iteration (nested loops over
`visited`). A loop whose iterations spend or deposit potential on values it
modifies can declare `cost amortized time O(...)`. Callers count an
amortized bound as an ordinary `O(...)` bound. A function that calls
`List.push` once per item states plain `cost time O(items.length())`.

```strat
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

type Reader(text: String, position: UInt64)
  invariant position <= text.length()

fn Reader.skip_digits(mut self)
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
  mut reader.skip_digits()
  assert reader.position == 2
}
```

### Theorems, `proof` blocks, `by bit_vector`, and `by evaluation`

- **`theorem`**: a ghost lemma (`requires` assumptions, `ensures` conclusions,
  no compiled code). A recursive theorem with `decreases` proves by induction;
  calling a theorem inside `assert forall i in ... => { ... }` instantiates it
  quantified over elements.
- **`proof { ... }`**: erased block inside a function containing theorem calls,
  statically proven `assert`s, and mutations to `proof` bindings and `proof`
  fields.
- **`proof let` / `proof var`**: erased bindings whose initializer runs in
  specification context (may hold proof-only types such as `Integer` or
  `Sequence[T]`, cannot use capabilities, and never moves runtime values).
  Top-level `proof let` defines a specification constant; local `proof let` and
  `proof var` are readable by subsequent `proof` blocks and loop invariants in
  the same scope. Runtime code cannot read them.
- **`choose` / `proof choose`**: existential elimination in `theorem` bodies,
  `proof` blocks, and (with the `proof` prefix) function bodies.
  `choose x: T where P(x)` or `choose x in domain where P(x)` proves
  `exists ... => P(x)` and introduces an erased binding `x` satisfying the
  domain and `P(x)` for the rest of the block. Runtime code cannot read the
  chosen binding.
- **`proof` fields**: erased fields on records and sum-type variants (for
  example `type Counter(value: Int64, proof steps: Integer)`). They occupy
  no runtime memory, are ignored by `Plain`, `Copyable`, `Comparable`,
  and `Decomposable`, may be omitted in patterns without
  `..`, and may be read or mutated only in specifications and `proof` blocks.
- **`proof` parameters**: erased parameters on functions, function types, and
  lambdas (for example `fn step(x: UInt64, proof witness: Integer, proof log: mut Sequence[Integer])`).
  Arguments are evaluated in specification context (may hold proof-only types
  and cannot use capabilities). A `proof mut` parameter accepts a `proof var`
  or `proof` field of a mutable place and obeys the same non-aliasing rules as
  runtime `mut` parameters. `proof` parameters cannot be `own` and are omitted
  from compiled code.
- **`assert cond by bit_vector`**: proves bitwise integer and boolean assertions
  with Z3's bit-vector theory, using the assumptions from the surrounding path.
  An assertion over bounded integers stays in bit vectors if it uses only
  bitwise operators, shifts, comparisons, sums, differences, and products,
  quotients and remainders by a power of two, such as `power(2, exponent)`. It
  then uses only the assumptions of the same form. Integers do not wrap in it.
  Bound a value in an enclosing `requires` or `if`: a bound in the premise of
  the assertion does not count.
  Each call counts as a value of its own there: `x == y` does not give
  `f(x) == f(y)`. Assert that equation before.
- **`assert cond by evaluation`**: evaluates a pure compile-time constant
  expression during `strat check` and makes the verified fact available to the
  prover (useful for compile-time lookup tables; prefer `ensures` for ordinary
  functions).

```strat
type TrackedCount(value: UInt64, proof steps: Integer)
  invariant steps == value

fn advance_tracked(count: mut TrackedCount, limit: UInt64)
  requires count.value <= limit
  ensures count.steps == limit
{
  proof let start: Integer = count.steps
  proof var added: Integer = 0
  while count.value < limit
    invariant count.value <= limit
    invariant count.steps == start + added
    decreases limit - count.value
  {
    count = TrackedCount(value: count.value + 1, steps: count.steps + 1)
    proof {
      added += 1
    }
  }
}

test "proof fields and proof bindings erase at runtime" {
  var count = TrackedCount(value: 1, steps: 1)
  advance_tracked(mut count, limit: 4)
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

fn low_bit(value: UInt64) -> UInt64
  ensures result == value % 2
{
  proof {
    assert (value & 1) == value % 2 by bit_vector
  }
  value & 1
}

let small_squares: List[UInt64] = [0, 1, 4, 9]

fn square_below_four(index: UInt64) -> UInt64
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

## 11. Calling C

A foreign declaration gives a C declaration a Strat signature. Use one for a
system or a device that Strat code cannot reach. Prefer Strat for everything
else: nothing proves C, and one wrong pointer can corrupt the whole program.

### Foreign functions and constants

`from` names the header that declares the C function. A quoted name after `=`
gives the C name when it differs from the Strat name:

```text
foreign fn cbrt(x: Float64) -> Float64 from "math.h"
  cost time O(1)

foreign fn absolute(value: Int32) -> Int32 = "abs" from "stdlib.h"

foreign let row: Int32 = "SQLITE_ROW" from "sqlite3.h"
```

A foreign constant is read like any other constant. Constant evaluation does
not know its value, so it is no pattern and no part of another constant.

The scheduler lets other tasks run while a foreign function blocks. Write
`foreign nonblocking fn` for a short function that never waits, which saves
the cost of telling the scheduler.

C code that forks a running program may only call `exec` or `_exit` in the
child. Running Strat code there is not supported.

A foreign function without `from` is defined in the module's *companion*, the
C file beside it. The companion of `sound/device.strat` is `sound/device.c`.
It includes the declarations that Strat generates from the signatures, so the
C compiler rejects a definition that disagrees with its signature:

```text
foreign fn count_byte(bytes: List[UInt8], byte: UInt8) -> UInt64
  ensures result <= bytes.length()
```

```c
#include "device.strat.h"

uint64_t count_byte(strat_uint8_list bytes, uint8_t byte) {
  uint64_t count = 0;
  for (uint64_t index = 0; index < bytes.length; index++) {
    if (bytes.data[index] == byte) count++;
  }
  return count;
}
```

Use a companion for macros, structs, variadic functions, declarations that
only one operating system has, and `errno`, which C must read before it
returns.

The compiler refuses these features of C in foreign code:

| Feature | Reason |
|---|---|
| A constructor or destructor function | C would run it before or after `main`, where no capability shows its effects |
| A thread-local variable | A task can move to another thread between two calls, and would find another value |
| A common symbol, from the attribute `common` | Several C files would share one variable by its name |
| An `ifunc` on Linux | The system would select its code when the program starts, before `main` |
| Code that needs an executable stack, such as the address of gcc's nested function | The stacks of a program are not executable |

Two C files of a program cannot define the same function or variable. Declare
it `static` where only its own file uses it. A definition with the attribute
`weak` gives way to an ordinary one, and of several weak ones the first is
linked.

| Strat | In a companion | From a header |
|---|---|---|
| A number or `Bool` | The C type of the same width, `bool` | The same |
| `mut` number | A pointer | The same |
| `List` of numbers | `strat_uint8_list`, with `data` and `length` | A pointer to the elements |
| `mut List` of numbers | A pointer to a `strat_uint8_buffer`, whose elements C may change and whose `length` C may set up to `capacity` | A pointer to the elements |
| `c_string.CString` | `const char *` | The same |
| A function of numbers | A struct such as `strat_callback_int32_int32`, called as `f.call(f.context, x)` | |
| Foreign type | Its C type | The same |
| Result `Option` of a foreign type | Its C type, where `NULL` or a negative integer is `None` | The same |

C converts each number that it gives to a `Bool`: every number but zero is
`true`.

Callers prove `requires`. The compiler trusts `ensures`, `modifies`, `cost`,
and `can`, so a wrong clause can make a false proof. C must not keep a
pointer that it receives after it returns, except a function that captures
nothing.

### Text

A companion receives text as the `List[UInt8]` that `text.bytes()` views,
without a copy. A C function that reads up to a zero byte receives a
`CString`, which ends with the only zero byte in it:

```text
use standard.c_string

foreign fn measure(text: c_string.CString) -> UInt64 = "strlen" from "string.h"
```

`CString.from_text(text)` copies the text, and is `None` when the text
contains a zero byte, at which C would cut it short. C returns no text,
because its encoding and its owner are unknown: let C fill a
`mut List[UInt8]`, and read that with `String.from_utf8`.

### Foreign types

A foreign type is a pointer to a quoted C type, or an `Int32` or `Int64` that
names a resource. `released by` names the C function that receives the value
when Strat drops it:

```text
foreign type Statement: "sqlite3_stmt" from "sqlite3.h"
  released by "sqlite3_finalize"

foreign type Descriptor: Int32 from "unistd.h"
  released by "close"

foreign fn sqlite3_step(statement: mut Statement) -> Int32 from "sqlite3.h"
```

Only C creates a foreign value, and no code can copy one. Pass it as `mut` to
a function that may change the state behind it, and as `own` to transfer it to
C without a release. A function that receives it for reading claims that it
changes nothing, that several tasks may call it at once, and that its result
stays the same until a call receives the same value as `mut`. The prover
relies on that claim. A value does not keep another one alive.
When C requires one resource to outlive a second, store both in one opaque
type and declare the dependent field first.

### Structs

A C struct has no Strat layout, because its padding and its fields differ
between systems. Keep the struct in the companion, behind a foreign type
without `from`, and read its fields through functions. The C compiler then
takes the layout from the system's header:

```text
foreign type FileStatus: "struct stat"
  released by "free_status"

foreign fn read_status(descriptor: Int32, error: mut Int32) -> Option[FileStatus]
  can system.foreign_io

foreign nonblocking fn read_size(status: FileStatus) -> Int64
```

```c
#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>

#include "status.strat.h"

struct stat *read_status(int32_t descriptor, int32_t *error) {
  struct stat *status = malloc(sizeof *status);
  if (status != NULL && fstat(descriptor, status) == 0) return status;
  *error = errno;
  free(status);
  return NULL;
}

int64_t read_size(struct stat *status) { return status->st_size; }

void free_status(struct stat *status) { free(status); }
```

When a caller needs only a few numbers, skip the foreign type: C writes each
number to a `mut` parameter.

### Effects, manifests, and tests

A foreign function that reaches outside its arguments declares
`can system.foreign_io`, after `use standard.system`. Nothing can
fake `system.foreign_io`, so wrap it in a capability that tests can provide, and
implement that capability in `main`. A foreign function without `system.foreign_io`
claims that its result depends on its arguments alone. C receives no other
capability, so a foreign function uses only `system.foreign_io`, `panic`, and
`run_forever`.

A package that contains foreign code lists the headers that it uses, each
with the libraries to link. The project approves each such package except
the one at its own root:

```toml
[foreign]
"math.h" = ["m"]
"sqlite3.h" = ["sqlite3"]
```

```toml
[project]
foreign = ["acme.sqlite"]
```

A name that ends in `.framework` names a framework of the macOS SDK:

```toml
[foreign]
"objc/message.h" = ["objc", "AppKit.framework"]
```

A build for Linux skips frameworks, so one manifest serves both systems. The C
code must then leave out the calls, for example with `#ifdef __APPLE__`. If a
call remains, the build fails and names the frameworks that it skipped. A
library that only Linux has fails a build for macOS. A companion is a C file.
It can call Objective-C through `objc_msgSend`.

Approval trusts the whole package. Its C can reach the system without
declaring `system.foreign_io`, so a grant such as `"acme.sqlite" = []` does not confine
it, and a false `ensures` in it can make a false proof anywhere in the project.

A manifest names no directory, because a library's location differs between
machines. For a library outside the C compiler's search path, name its
directories in `STRAT_CFLAGS`. A directory may hold a shared library or an
archive of the name, and `strat` prefers the shared one. A program loads a shared
library, so it holds the path of the directory where `strat` finds it. On macOS the
library names itself: its install name must be an absolute path or start with
`@rpath/`, else the program does not start. Foreign code cannot declare a
thread-local variable.

On macOS each label of inline assembly starts a variable of its own, which the
linker may place anywhere. A label that marks the end of embedded bytes needs
the directive `.alt_entry` where the section continues after it. Without the
directive, a loop to that label does not stop at the end of the bytes, and
`strat` cannot detect the mistake. The number of the bytes needs no label.

```sh
export STRAT_CFLAGS="-I/opt/homebrew/include -L/opt/homebrew/lib"
```

The flags apply to all C that `strat` compiles, so a change of them compiles
everything again.
The flags that `strat` requires come after them, so `-std=gnu11` in
`STRAT_CFLAGS` has no effect, and a macro such as `_GNU_SOURCE` belongs in the C
file.

Every command compiles the foreign code of the packages that it checks. A
change to a header, a companion, or a file that inline assembly embeds runs the
tests that reach its module again.

## Appendix: The strat Command

| Command | Effect |
|---|---|
| `strat new NAME` | Create package `NAME` in a new directory |
| `strat check [FILE]` | Report all diagnostics for the project and dependencies; prove the code once it has no errors |
| `strat test [PATH...]` | Check and run uncached tests (`--match TEXT`, `--release`, `--verbose`) |
| `strat run [--release] [FILE] [ARG...]` | Build and run (use `--` before args starting with `-` or ending in `.strat`) |
| `strat build [-o PATH] [--dev] [--target TARGET] [FILE]` | Release build; rejects reachable `todo` |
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
  `linux-arm64`, or `macos-arm64`. For foreign code, which the standard
  library has too, the C compiler must be `clang`, and `STRAT_CFLAGS` must
  name the target's headers and libraries, with `-isysroot` for macOS or
  `--sysroot` for Linux.
- **Environment variables:** `STRAT_CC`, `STRAT_CFLAGS`, and `STRAT_Z3`
  override the C compiler, the flags of foreign code, and the Z3 path. Builds
  keep frame pointers and the names of functions; set the x86-64 CPU level under
  `[build]` ([Chapter 6](#packages-capability-grants-and-projects)).
- **Inspecting signatures and the standard library:** `strat-show PATH...`
  prints signatures for any module, type, or definition (for example,
  `strat-show List`, `strat-show String.split`, `strat-show standard.json`);
  accepts `--body`, `--json`, and `-C DIRECTORY`.
