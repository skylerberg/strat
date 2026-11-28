# Truss Current Design

Truss is a language for a time when LLMs write code faster than tools can
build, test, and verify it. Development time then goes to builds, test
suites, bugs, conflicts between agents, and security problems. Truss is
designed to make each of those cheap ([GOALS.md](GOALS.md)).

## Contents

- [Overview](#overview)
- [Source files](#source-files)
- [Lexical elements](#lexical-elements): [Comments](#comments), [Names](#names), [Keywords](#keywords), [Number literals](#number-literals), [String literals](#string-literals), [Rejected sequences](#rejected-sequences), [Line breaks](#line-breaks)
- [Files and definitions](#files-and-definitions): [Scope](#scope)
- [Types](#types): [Built-in types](#built-in-types), [Type definitions](#type-definitions), [Tuple types](#tuple-types), [Recursive types](#recursive-types), [Generic parameters](#generic-parameters), [Invariants](#invariants)
- [Values and ownership](#values-and-ownership): [Parameter modes](#parameter-modes), [Copying](#copying), [Views](#views), [Lending methods](#lending-methods), [Loops](#loops), [Cursors](#cursors), [Lambdas](#lambdas), [Handles](#handles)
- [Constants](#constants)
- [Functions](#functions): [Calls and arguments](#calls-and-arguments), [Explicit type arguments](#explicit-type-arguments), [Conditions](#conditions), [Termination](#termination), [Cost clauses](#cost-clauses), [Function types](#function-types), [Callback contracts](#callback-contracts)
- [Methods](#methods): [Overloads by receiver mode](#overloads-by-receiver-mode)
- [Statements and blocks](#statements-and-blocks): [Patterns](#patterns), [`match`](#match), [`is` and `let ... else`](#is-and-let--else), [Errors](#errors), [Ranges and collection literals](#ranges-and-collection-literals)
- [Expressions](#expressions): [Operators](#operators), [Integers](#integers), [Floats](#floats)
- [Failure](#failure)
- [Capabilities](#capabilities): [Standard capabilities](#standard-capabilities), [`main`](#main), [Grants](#grants)
- [Parallelism](#parallelism)
- [Concurrency](#concurrency): [Shared state](#shared-state)
- [Strings](#strings): [Tagged templates](#tagged-templates)
- [Traits and laws](#traits-and-laws): [Implementations](#implementations), [Associated types](#associated-types), [Associated capability sets](#associated-capability-sets), [Equality](#equality), [Deriving](#deriving), [Method lookup](#method-lookup), [Dispatch](#dispatch)
- [Tests](#tests)
- [Proofs](#proofs): [Bodies and contracts in proofs](#bodies-and-contracts-in-proofs), [Writing specifications](#writing-specifications), [What proofs do not model](#what-proofs-do-not-model)
- [Unfinished code](#unfinished-code)
- [Debug output](#debug-output)
- [Modules and visibility](#modules-and-visibility): [Module paths](#module-paths), [The prelude](#the-prelude), [Visibility](#visibility)
- [The standard library](#the-standard-library): [Maps and sets](#maps-and-sets), [Conventions](#conventions)
- [Packages](#packages): [Versions](#versions), [The registry](#the-registry)
- [Target CPUs](#target-cpus)
- [Omitted features](#omitted-features)

## Overview

Three decisions shape the rest of the design.

**The signature is enough to meaningfully review the code.** A signature carries
the types, the capabilities, the contract, and the cost of a function, and the
compiler proves that the body meets them:

```truss
public fn binary_search(sorted: List[Int64], target: Int64) -> Option[UInt64]
  requires is_sorted(sorted)
  ensures match result {
    Some(index) => sorted[index] == target
    None => !contains(sorted, target)
  }
  cost time O(log(sorted.length()))
  cost allocations == 0
```

This signature has no `uses` clause, so the function is pure. A caller's types
and proofs depend on the signature and never on the body. A reviewer therefore
reads signatures instead of bodies. The cost is that a signature must state
every effect and every failure of a call: an operation that can fail is a proof
obligation or a declared `Panic`. See [Proofs](#proofs).

**No two names alias a value that either can mutate.** This is mutable value
semantics. A call can then mutate only its `mut` arguments and the state behind
the capabilities it uses, code that runs in parallel has no data races, and a
value is freed when its owner's scope ends. The cost is that a reference cannot
be stored. Views, lending methods, and cursors do the jobs of stored references.
See [Values and ownership](#values-and-ownership).

**Effects are capabilities.** A non-pure function must list the capabilities it
`uses`. Its caller provides the capability implementations. A test provides
fakes, so its result is deterministic and is cached until the code it runs
changes. See [Capabilities](#capabilities).

These reasons recur. A later section cites one by name instead of restating
it:

| Principle | Statement |
|---|---|
| O(change) | Building, testing, and proving an edit cost in proportion to the edit, not to the project. |
| Determinism | A test and a proof give the same result on every run and every machine, so results are cached and no test is flaky. |
| Local reasoning | A statement's types, a function's ownership, and a definition's proofs are decided from that unit and the signatures it names. |
| Nothing hidden | An allocation, a mutation, an effect, a failure, and a transfer of control are each written where they happen. |
| One spelling | A construct has one written form. A second form would make files differ until they are formatted. |
| LLM habits | LLMs write the syntax of other languages by habit. A habit that Truss would read differently is an error, never a different meaning. |
| Parallel agents | Several agents edit one codebase at once. A routine edit touches few files, and two correct edits merge into a correct program. |

## Source files

Rules: [Source files](SPECIFICATION.md#source-files).

The invisible characters behind known attacks are an error anywhere in a
source file, including inside a string literal.

| Characters | Attack |
|---|---|
| Bidirectional controls | Code is displayed in a different order from the order it compiles in: the "Trojan Source" attack (CVE-2021-42574). Truss has no comments, so a string literal is where the attack would hide. |
| Control characters, such as escape and backspace | A terminal hides or rewrites lines in the output of `cat` or `git diff`. |
| Other invisible characters, such as zero-width spaces and Unicode tag characters | Two strings look identical, or a file carries text that a human reviewer cannot see and an LLM reads: a prompt injection. |

The zero-width joiner, the zero-width non-joiner, and the variation
selectors stay legal, because emoji and scripts such as Persian need them.
The rule therefore stops the known attacks and not every covert channel: a
run of variation selectors can still carry hidden bytes in a string. Closing
that channel needs rules for where each character may appear in every
script, so it is left to review tools.

Each language version pins a Unicode version, as Java's specifications do.
The forbidden characters come from Unicode data that changes every year.
Without the pin, whether a file compiles would depend on the build of the
compiler.

## Lexical elements

Rules: [Lexical elements](SPECIFICATION.md#lexical-elements).

### Comments

Truss has no comments. A comment goes stale, and LLMs write too many comments.
The content of a comment moves into a form that the compiler checks:

| Content of a comment | Form in Truss |
|---|---|
| The purpose of a definition | Its name |
| The behavior of a function | Its signature, `requires`, and `ensures` |
| A fact that always holds | An invariant or a law |
| The cost of a call | A `cost` clause |
| An example of use, or a requirement | A test and its name |
| The reason for a piece of code | A name, such as `treat_missing_account_as_empty` |

### Names

Rules: [Names](SPECIFICATION.md#names).

**Names are ASCII.** This prevents confusable-character attacks.

### Keywords

Rules: [Keywords](SPECIFICATION.md#keywords).

Keywords of other languages, such as `loop` and `async`, are reserved so
adding them in a later language version does not break existing code.

### Number literals

Rules: [Number literals](SPECIFICATION.md#number-literals).

| Rule | Reason |
|---|---|
| A literal takes its type from its context, and has no suffix. | *One spelling:* `3` is written one way for every integer type. |
| A literal operand takes the type of the other operand. | Typing never consults `impl`s, so adding an `impl` never makes an existing literal ambiguous, as Go's untyped constants do. |
| A leading zero is an error. | `0755` is octal in C and the shell, where it sets file permissions. Read as decimal, it would silently set the wrong permissions (*LLM habits*). |

[Functions](#functions) explains how a local that is declared from a literal
gets its type.

### String literals

Rules: [String literals](SPECIFICATION.md#string-literals).

| Rule | Reason |
|---|---|
| A raw string has no escapes. | A regular expression or a Windows path keeps its backslashes, without the doubling that causes bugs. |
| The closing `"""` sets the indentation, and every line starts with it. | A raw string is indented with the code around it. A line that mixes tabs and spaces is an error instead of a silent change to the text. |
| An interpolation starts at `${`. | A single `{` or `$` as the marker would need escapes throughout JSON, regular expressions, and shell text. `${` is rare in ordinary text, as JavaScript's template literals show. |
| Text that contains `${` opens the string with more `$`s. | A longer delimiter is already the remedy for text that contains `"""`. A fixed escape such as `$${` would make one sequence special in a string that has no escapes. |

### Rejected sequences

Rules: [Rejected sequences](SPECIFICATION.md#rejected-sequences).

`--x` could mean `-(-x)`, and `//` could be two divisions. Both are errors, so a
habit from another language never compiles to a different program. Rejecting a
sequence also keeps it free: a later language version can give `//` a meaning
without changing existing code.

### Line breaks

Rules: [Line breaks](SPECIFICATION.md#line-breaks).

A line break ends a statement when the token before it can end a statement
and the token after it can begin one. This is Scala's rule. It accepts the
layout that Truss code uses:

```truss
type Shape =
  | Circle(center: Point, radius: Float64)
  | Empty

fn area(shape: Shape) -> Float64
  cost time O(1)
{
  todo
}

let active_names = users
  .filter(fn(user) { user.is_active })
  .map(fn(user) { user.name.copy() })
```

| Rule | Used by | Effect on this layout |
|---|---|---|
| The tokens on both sides decide. | Scala, Truss | Accepted. |
| The token before the break decides. | Go | Rejects a variant that starts with `\|`, a clause on the line after a signature, a `{` after the clauses, and a method chain with `.` at the start of a line, which LLMs write by habit. |
| A line continues whenever the next line can continue it. | JavaScript | Accepted, but a line that starts with `(` silently becomes a call of the line before. |

Truss reads a line that starts with `-` as a new statement. If the author
meant a subtraction, the statement leaves an unused value, which is an error,
so the misreading never compiles.

## Files and definitions

Rules: [Files and definitions](SPECIFICATION.md#files-and-definitions).

### Scope

Rules: [Scope](SPECIFICATION.md#scope).

| A binding shadows | Allowed | Reason |
|---|---|---|
| A local or a parameter of an enclosing scope | No | The inner binding loses an update or reads a stale value, as an inner `err :=` does in Go. C# and Java reject it too. |
| A function, constant, or theorem of its module | Yes | Shadowing is safe because calls to the shadowed definition fail to type-check. Rejecting it would let a new definition in one file break a local in another (*parallel agents*). |
| A module | Yes | Uses of the module through the local fail to type-check, and rejecting it would forbid locals such as `text` or `list` whenever that module is imported. |
| A type, trait, or capability of its module, shadowed by a generic parameter | No | An `impl` header declares the names in its brackets, so `impl Shown for Box[Marker]` would bind a type parameter instead of the type `Marker`. |

## Types

Rules: [Types](SPECIFICATION.md#types).

### Built-in types

Rules: [Built-in types](SPECIFICATION.md#built-in-types).

| Rule | Reason |
|---|---|
| A size, a length, and an index are `UInt64`, and an offset is `Int64`. | A length is never negative, and a bounds check is one comparison. A subtraction that may go below zero is a compile error, so an unsigned index does not wrap. |
| A `Character` is a Unicode scalar value. | It has a fixed size, so it is `Plain`, and its definition is stable across Unicode versions. Grapheme cluster boundaries vary by Unicode version, so a grapheme is a string slice. |

### Type definitions

Rules: [Type definitions](SPECIFICATION.md#type-definitions).

| Rule | Reason |
|---|---|
| A type keeps its fields in declared order. | Diagnostics, fixes, derived `Ordered`, and derived `Serialize` all read one canonical field order. |
| Record memory layout is unspecified. | Reordering fields reduces padding without breaking programs, as in Rust and Zig. C interop would need an explicit layout declaration such as Rust's `repr(C)`. |

### Tuple types

Rules: [Tuple types](SPECIFICATION.md#tuple-types).

A loop over a map, an `enumerate`, or a `zip` yields records whose field
names stand for positions: `key` and `value`, `index` and `element`, `first`
and `second`. Matched by name, they bind those placeholder names, and a
descriptive name costs a label, as in `(key: word, value: count)`. A tuple
type declares that its field order is part of its API, so a tuple pattern
binds each field by position to a name the reader chooses:
`for word, count in counts`.

| Rule | Reason |
|---|---|
| A record matches by position only where it is declared a tuple type. | Reordering two fields of an ordinary record would otherwise silently swap every positional binding. |
| A tuple pattern has no parentheses. | Parentheses match fields by name in every type, so pattern semantics never depend on whether the scrutinee is a tuple type. `for (_, group) in groups` is rejected (*LLM habits*). |
| A tuple pattern is the whole pattern of a `let`, a `var`, or a `for`. | Without parentheses it cannot nest, and in a `match` arm or a lambda's parameters a comma already separates values. |
| A tuple type is constructed positionally, then by label. | Field order is part of its API and construction names the type explicitly. Patterns take their type from the scrutinee, so parenthesized patterns still match by name. |
| In a tuple pattern or positional tuple construction, a bare name matching another field is an error. | `for value, key in ports` would bind each key as `value`, and `Span(end, start)` would put `end` in `start`. |

### Recursive types

Rules: [Recursive types](SPECIFICATION.md#recursive-types).

A recursive variant is marked `indirect`, so the allocation is written where
the type is declared (*nothing hidden*).

### Generic parameters

Rules: [Generic parameters](SPECIFICATION.md#generic-parameters).

Generic code is monomorphized, so a generic function costs nothing at run
time. Monomorphization rules out polymorphic recursion.

**A value parameter is a `UInt64`.** A type depends on a value only where
the value fixes the type's layout or identity, as the length of
`Array[UInt8, 32]` does. Each such value is a count, and the body compares
it with lengths, which are `UInt64`. A choice among a few cases is a type
parameter over marker types, which can carry an impl for each case. A
signed value parameter would serve only arithmetic on type arguments, such
as the exponents of units of measure, and a type argument holds no
arithmetic. The parameter's type is still written, as `count: UInt64`, so
the declaration states the type that the body sees.

### Invariants

Rules: [Invariants](SPECIFICATION.md#invariants).

**An invariant holds wherever other code can observe the value, and a body
may break it in between.** `SortedList.insert` appends an element and then
moves it into place. No code observes the list while it is unsorted: the
list has no alias, a panic ends the program, and a capability call always
returns to its caller. A private method that takes `mut self` neither
assumes the invariant on entry nor establishes it on return, so `insert` can
call a helper while the list is unsorted.

**An invariant cannot call a function whose proof depends on its type.** A
contract is proven only for arguments that satisfy their invariants, so any
function that uses or constructs the type assumes the invariant. Calling
such a function inside the invariant creates a circular proof, whether the
function takes `self` or constructs the type indirectly.

**An invariant cannot call a function on a part of the same type either,**
such as `rest[0].head()`. Allowing it soundly would require checking that
every path back to the invariant passes only strictly smaller parts, because
a callee that constructs a larger value around its argument would still
close an unsound cycle. Constraints on recursive parts are stated over their
fields with patterns instead.

| Rule | Reason |
|---|---|
| An invariant belongs to the whole type, never to one variant. | It can state facts across all variants, and a clause after the last variant is unambiguous. Per-variant conditions use `match` or a constrained field type. |
| An invariant clause calling a module-private definition is opaque outside its module. | Other modules cannot see the private definition and cannot construct a value that breaks the clause without proving it. |
| A type with an invariant can still expose its fields. | An invariant constrains values; `opaque` controls construction and hides representation ([Visibility](#visibility)). |
| A private `mut self` helper suspends only its own type's invariant. | Its fields' invariants belong to their types, so the helper assumes and preserves them instead of re-proving unchanged facts such as UTF-8 validity. |
| Other packages neither assume nor prove an opaque type's invariant. | They cannot construct the type, so they cannot break its invariant. Guarantees for other packages belong in the contracts of its public functions. |

## Values and ownership

Rules: [Values and ownership](SPECIFICATION.md#values-and-ownership).

Under mutable value semantics, a value is freed when its owner's scope ends,
so there is no garbage collector. There is no mutable global state either: a
top-level `let` is a constant, so tests can share one process.

Four guarantees made elsewhere in the design depend on mutable value
semantics:

| Guarantee | Failure with aliasing |
|---|---|
| A call mutates only its `mut` arguments and the state behind the capabilities it `uses`. | A callee mutates a value through an alias that its signature does not mention. |
| A method may break its type's invariant partway through an update ([Invariants](#invariants)). | An alias observes the half-updated value. |
| The branches of a `parallel` or `concurrent` block have no data races ([Parallelism](#parallelism)). | Two branches mutate one value through two names. |
| Amortized cost bounds compose ([Cost clauses](#cost-clauses)). | Two references to one structure each spend its potential. |

Rust also forbids aliased mutation. It keeps references that can be stored,
and pays with lifetime parameters in signatures and types. Truss gives up
stored references instead, as Hylo does. No signature carries a lifetime,
and the ownership check reads one function at a time: its body and the
signatures it calls (*local reasoning*).

| Use of a reference | Replacement |
|---|---|
| Pass an argument by reference | [Parameter modes](#parameter-modes) and [views](#views) |
| Return a reference to a part of a value | [Lending methods](#lending-methods) |
| Iterate with an iterator that borrows its collection | [Loops](#loops) by position, and [cursors](#cursors) |
| Capture a variable in a closure | Capture by view ([Lambdas](#lambdas)) |
| Share mutable state between threads | A capability implementation ([Concurrency](#concurrency)) |

### Parameter modes

Rules: [Parameter modes](SPECIFICATION.md#parameter-modes).

| Rule | Reason |
|---|---|
| The call site declares `mut` and `own`. | *Nothing hidden.* The call shows which arguments it mutates or moves, and a search for `mut scores` finds every call site that can mutate `scores`. |
| A temporary takes no mode keyword. | A temporary has no other owner, so the keyword would tell the reader nothing. |
| `own` can move one field out of a record. | Without a partial move, taking one field means copying it or moving the whole record. |

### Copying

Rules: [Copying](SPECIFICATION.md#copying), [Strings](SPECIFICATION.md#strings).

A copy that can allocate is explicit: a call of `copy()` (*nothing hidden*).
Only a `Plain` value copies implicitly. A `Plain` value has a fixed size and
owns no heap memory, so its copy is a bitwise copy.

The compiler derives `Plain` and `Copyable` from a type's fields. An opaque
type declares them instead. If they were derived from fields that other
packages cannot see, those packages would depend on the fields: adding a
`String` field would break every package that copied the type implicitly. A
type that is not opaque shows its fields, so the same edit is a visible
change to its API.

| Rule | Reason |
|---|---|
| A name bound to a `Plain` value is a copy, not a view. | A `Plain` value copies wherever moved; viewing it in a `let` would forbid mutating `point.x` while the `let` is live, unlike integers. |
| A handle is not `Copyable`. | Copying one would duplicate an operating-system handle, which can fail, and `copy()` cannot fail. |
| Generic code copies only under a `Copyable` bound. | An unbounded type parameter then accepts every type, handles included. |
| A string literal is a `String` constant, copied where an owned `String` is needed. | Every owned `String` owns its buffer, avoiding a run-time static-buffer test on every write, drop, and copy. |

### Views

Rules: [Views](SPECIFICATION.md#views).

A view is a read-only reference to a value that another variable owns.
While a view is live, its original cannot be mutated or moved. This prevents
a dangling view: a `push` may reallocate the list that a range views.

**Making a view does not make a copy.** A view is observationally equivalent
to a copy: its original cannot be mutated while the view is live, so a read
through the view returns the value that a copy would hold.

**A view is second-class, as in Hylo.** It can be bound, passed as an
argument, and held in a local record or collection, but it cannot escape the
function that made it. The ownership check therefore never relates a view to
anything outside one function (*local reasoning*), and an edit to one body
invalidates the check of that body alone (*O(change)*). The cost is that no
data structure holds a view after the function returns. Code that keeps a
value takes it as `own` or copies it.

**A returned view is assumed to view every read-only and view argument.** A
signature therefore never says which argument the result views. Rust says
which with a lifetime parameter. Truss's rule over-approximates: an argument
that the result does not view stays immutable while the result is live. The
rule excludes `Plain` arguments, such as indexes, so that case is rare.

**A view is a mode of `List` and `String`, written `view T`, not a separate
type.** A second type would duplicate every collection method and force
copies across APIs. With one type, ownership of storage is stated only where
it matters: fields, type arguments, return types, and stored parameters.

**Views are read-only; elements are mutated through a mutable range,** as in
`sort(mut items[1..])`. Mutable access always names the underlying place so
ownership checks can prove disjointness against sibling arguments and views,
and proofs write updates back to that place. Storing mutable slice access in
a variable would allow aliased mutation of overlapping ranges.

**A view implements a trait through a compiler-derived `impl`.** Methods
defined in the viewed type's `impl` forward to the owner's implementation,
which rejects `own` or `mut` parameters that would write or drop borrowed
elements. Inherited methods instantiate with `Self = view T`, copying and
dropping only views. Checking the derived `impl` under the ordinary `impl`
rules enforces every required trait uniformly. Views can therefore implement
`Ordered` (inheriting `max`, `min`, and `clamp`), so views work as `Map` keys
and in `sort`.

| Rule | Reason |
|---|---|
| Viewness is derived from a type's fields and type arguments. | A view cannot escape inside a record or collection, and only the viewed part is annotated. |
| Generic code that keeps a value requires `Storable`. | A type parameter may stand for a view, and the bound stops generic code from storing one. |
| `mut` access is never stored. | It lasts for one call, one iteration, or one `provide mut` block, so ownership checks track no mutable reference across statements. |
| A range passes `mut` only to a parameter declared `modifies items[..]`. | A range has no capacity of its own, so `push` would overwrite following elements. `modifies items[..]` guarantees unchanged length so one function serves lists and ranges. |
| Read-only arguments ignore `view` when matching parameter types. | A view shares the layout of its owned type and read-only parameters cannot mutate, drop, or store it, letting `view String` look up `Map[String, Int64]` without allocating. |
| A `List` or `String` place at an undecided type parameter infers a view (e.g., `Some(names[0])`). | Moving the place is illegal; inferring a zero-cost tracked view avoids requiring `copy()` unless ownership is declared. |
| A parameter declared `T` is borrowed for the call; `view T` may be stored in the result. | Most functions only read arguments, so `T` promises nothing stays borrowed while `view T` alerts the caller's ownership check. |

### Lending methods

Rules: [Lending methods](SPECIFICATION.md#lending-methods),
[Indexing](SPECIFICATION.md#indexing).

A method cannot return `mut` access to a part of `self`, because `mut`
access is never stored, and `scores[i] += 1` needs that access. A lending
method lends the part to the caller instead, for the rest of the caller's
statement. Indexing a type other than a `List` or an `Array` is
a lending method of the prelude trait `Index`, so a user's collection gets
the syntax of a `List`.

**No code of a lending method runs after the lend.** Swift's `_read` and
`_modify` accessors also lend a part for one access, but they are
coroutines: the accessor suspends at the lend and resumes when the access
ends, so it can, for example, update a cached total. Truss gives up the
resumption for two reasons:

1. A reader of a call would have to follow code that runs after the
   caller's statement.
2. The ownership check and the prover would need rules for a statement that
   exits early while the accessor is suspended.

The cost falls on a type that must update other state when a part is
mutated. Such a type takes the new value in an ordinary method, as
`IndexAssign.assign` does for `bits[i] = true`.

| Rule | Reason |
|---|---|
| Reading an element and mutating it in place are separate traits, `Index` and `IndexMut`. | A packed collection such as `BitSet` has no place to lend `mut`; it implements `Index` and `IndexAssign`. |
| A method may lend a computed value, and mutating it is not written back. | Writing back would require code to run after the lend. |
| A method lends a part of its first parameter or a whole value it built, never a part of an owned local. | The method's stack frame need not outlive the call, so it compiles as an ordinary function and supports recursion. |
| A lending call lends its whole receiver. | The method was proven assuming nothing else accesses `self` while the part is lent. |
| An element or range of a `List` or `Array` is a place, not a lending call. | A lending call locks its whole receiver; treating elements as places lets disjoint elements such as `mut items[0]` and `items[1]` pass side by side. |

### Loops

Rules: [Loops](SPECIFICATION.md#loops).

A `for` loop over a collection visits it by position: the loop evaluates
`count()` once, and each iteration is lent `element(position)`. The
alternative is a generator: a method that is suspended between
iterations. A generator keeps its locals alive across the loop's body, and
it needs rules for the code that runs when the loop exits early. That is
the coroutine that lending methods avoid.

In a loop by position, the collection's code runs only inside `count` and
`element`. A loop over a `List` or an `Array` calls no
`element`: each iteration is lent the element place `items[position]`. The
ownership check, the prover, and code generation therefore treat the loop as
a loop over a range of positions, and it compiles to a plain loop. The
prover takes the loop's facts from the contract of `element`: each position
is in bounds, each element is visited once, and the loop terminates. Most
loops therefore need no annotation, and a user's collection gives its loops
the same facts as a `List` by stating the same contract.

The cost is that a loop by position visits one collection, and the
collection must have positions. Such a loop cannot advance two sequences
together, so it cannot express `zip`, a merge, or `peek`. A tree has no
positions. [Cursors](#cursors) cover both cases.

| Rule | Reason |
|---|---|
| `for` loops dispatch through `Iterable`, `IterableMut`, and `IntoCursor`, never by method name. | Trait bounds let generic code loop over type parameters, inherit `map`/`filter`/`fold`, and rely on the trait contracts. |
| Lending elements to read and to mutate are separate traits, `Iterable` and `IterableMut`. | A packed collection such as `BitSet` has no place to lend `mut`. |
| Consuming a collection is a separate trait, `IntoCursor`, with `type Cursor: Cursor`. | Views such as `view List` or `Keys` are iterable without owning elements to yield, while `Heap` yields owned elements without positions. |

### Cursors

Rules: [Cursors](SPECIFICATION.md#cursors).

A cursor gives values one at a time through `next`. It is a value of a type
that the program declares, and its state is in its fields. Its size, its
allocations, and whether it is a view are therefore in its type, and it can
be stored, passed, and returned.

| Rule | Reason |
|---|---|
| A cursor never holds `mut` access. | `mut` access is never stored. A `mut` loop mutates elements in place, by position. |
| A tree is visited by recursion, by `fold`, or by a cursor that holds an explicit stack. | *Nothing hidden.* The stack's allocations are written. C# and Python allocate the same stack behind a recursive generator. |
| A terminating cursor implements `FiniteCursor`, adding a decreasing `remaining()`. | Loops over it terminate without annotations, and generic code and adapters such as `Take` can bound on it. |
| `Zip` is a `FiniteCursor` where its first cursor is. | A type has one `impl` of each trait, so `Zip` cannot also implement it when only its second cursor is finite. |
| `Chain` and `Peekable` are not `FiniteCursor`s. | Adding two `UInt64` counts can overflow, and a saturating sum need not decrease. |

### Lambdas

Rules: [Lambdas](SPECIFICATION.md#lambdas),
[Function types](SPECIFICATION.md#function-types).

A lambda captures local variables by view, and it cannot mutate them.
Read-only capture makes every lambda safe to call from parallel branches, so
any lambda can be passed as a comparator, to `map`, or as a `parallel`
callback. It also leaves one kind of function type, where Rust has `Fn`,
`FnMut`, and `FnOnce`. The cost is that a closure cannot accumulate state.
State that is updated from one call to the next goes in a `for` loop or a
method such as `fold`, and behavior with state is a record that implements
a trait.

A lambda states no contract, so what it knows of its arguments comes from
the callee. A parameter's function type states that fact in a `requires`,
as in `make: (fn(index: UInt64) -> Element requires index < count)`, and a
lambda passed for `make` may rely on `index < count`. The callee's contract
names the lambda's results as `make.ensures(index, element)`, which the
caller reads from the lambda's body
([Callback contracts](#callback-contracts)).

| Rule | Reason |
|---|---|
| Only a lambda that captures nothing can be stored; function parameters are non-escaping unless `own`. | A capturing lambda is a view, and a view cannot escape. |
| Lambda parameter types are decided before the body is checked. | *Local reasoning.* Checking the body first, as in Rust, produces distant "type annotations needed" errors. |
| A lambda parameter may annotate its mode and type. | Because inference stops at the statement ([Functions](#functions)), annotations avoid restating full types on stored lambdas or generic callees. |
| Parameter annotations write modes as signatures do; unannotated parameters write none. | Modes match signatures uniformly, and a bare mode keyword on a new binding would add no clarity. |
| A lambda declares no result type. | The body's expression already has a type checked against the expected function type. |
| `return` exits the lambda. | Non-local `return`, as in Kotlin's inline lambdas, obscures control flow. |
| A lambda has one form, `fn(x) { ... }`, passed inside call parentheses. | *One spelling.* Short arrows (`x => x * 2`) and trailing lambdas would create alternate forms. |
| A lambda names its parameters. | Implicit parameters such as `it` or `$0` are placeholders, not descriptive names. |
| A lambda has no `requires` or `ensures`; its body is its contract. | Callers read `visit.ensures` from the body, and callees cannot see a lambda's own `requires`. Reusable or opaque contracts use named functions. |

### Handles

Rules: [Handles](SPECIFICATION.md#handles).

A handle is released as memory is: when its owner's scope ends, on every
path. `?` and `return` therefore need no cleanup code.

A buffered writer is a resource whose release could lose data. Closing a
file that was only read loses nothing, but flushing a buffer can fail, and a
release has no way to report the failure. Rust's `BufWriter` loses writes
this way when it is dropped. So a writer is only lent: `write_with` lends
the writer to a function, flushes it afterward, and returns the first error.
User code never owns a writer that it could drop unflushed.

## Constants

Rules: [Constants](SPECIFICATION.md#constants).

**A constant's value may call any function that uses no capability.** Such a
function is pure, terminates, and cannot panic, and its result is the same
on every machine (*determinism*), so the compiler can run it. Truss
therefore has no second kind of function for compile time, as Rust has
`const fn` and C++ has `constexpr`: the `uses` clause already says which
functions can run. A lookup table or a `Regex` is then data in the program.
No code builds it at startup, and no mutable global holds it.

**A constant's value must be pure data.** Functions hold code addresses,
handles represent operating-system resources that exist only at run time,
and shared state would create mutable globals. An expression built solely
from literals, constructors, and constants is judged by the values it
actually constructs, so `shutdown: Option[Shutdown] = None` is valid even
though `Option[Shutdown]` could hold shared state. A function call's
result is judged by its concrete return type, which cannot mention a type
parameter. Collection literals are allowed because they hold only their
elements.

| Rule | Reason |
|---|---|
| `truss check` evaluates constants that call functions. | Proofs know the evaluated value, and evaluation failures surface during checking rather than in a later build. |
| A proof knows an evaluated constant up to visibility boundaries. | Scalars and visible fields are known concretely; opaque types from other packages remain abstract so `opaque` hides representation from proofs. |
| A proof knows collections and foreign opaque types by the contracts of the calls that build them. | Proofs reason about them through their specification-only `model()`. |
| A constant used in a type cannot call functions. | Types such as `Array[UInt8, digest_size]` must resolve during type checking without compiling or running code. |
| Constant values, parameter defaults, and `assert ... by evaluation` share one constant-expression rule. | Defaults that call pure functions need not become named constants; sites add limits only where needed (no calls in type counts; no type parameters in assertions). |
| A constant expression holds no `if`, `match`, or lambda of its own. | Complex logic lives in a named pure function instead. |
| A constant cannot depend on itself through called code. | Computing its value would require the value itself. |
| A `todo` reached during evaluation leaves tests that reach the constant incomplete. | The constant is unfinished code, like a `todo` function body, and unrelated tests still run. |

## Functions

Rules: [Functions](SPECIFICATION.md#functions).

**Type inference stops at the statement.** A signature is written in full,
and inside a body a variable's type is decided by its own `let` or `var`.
Rust, OCaml, and Haskell infer across a whole body, so a variable's type can
come from a use many lines later, and an error can be reported far from its
cause. In Truss the type is readable on the variable's own line, by a
person, an LLM, and the language server, and type checking stays fast
(*local reasoning*). The cost is an annotation where the statement alone
cannot decide, as in `var names: List[String] = []`.

A local declared from literals alone is the exception: it takes its type
from its first use. Otherwise `let limit = 10` would fix `limit` at `Int64`,
and code that works in `UInt8` or `UInt64` would annotate every such local.
Only the type of a literal is left undecided, and it can only become a
number type, so the declaration still tells the reader that the local is a
number.

### Calls and arguments

Rules: [Calls and arguments](SPECIFICATION.md#calls-and-arguments).

A record is declared as parameters are and built with the same labels. A
function's parameters have an order and a record's fields do not, so a call
takes positional arguments and a construction takes labels.

| Rule | Reason |
|---|---|
| Arguments are positional, with optional labels. | Most languages pass arguments positionally (*LLM habits*), and requiring labels does not prevent swaps when automated fixes label by position. |
| Labeled arguments follow positional ones, in any order. | Labels exist so callers need not recall order; Python, Kotlin, and C# allow any order, whereas Swift requires parameter order. |
| A positional argument cannot follow a labeled one. | Its target parameter would depend on preceding labels. |
| Arguments are evaluated in written order. | Readers follow left-to-right order, matching record construction. |
| A variable named like a parameter is still positional. | `gcd(second, first % second)` passes `second` to `first`; matching by variable name would make call semantics depend on caller names. |
| No declaration requires a label. | Call syntax stays uniform instead of depending on per-parameter declarations as in Swift. |
| Calls through function values take no labels. | Labels in function types would force conversions between types that differ only in parameter names. |
| A multi-field record takes no positional arguments unless it is a tuple type. | Field order is not part of a record's API. A variable sharing a field's name needs no label because its name already identifies the field. |
| Construction uses parentheses. | `{` always starts a block, avoiding Rust and Go's `if kind == Kind.Unit { x }` ambiguity. |

**A parameter with a default has one declaration.** A trait method may
declare a default only if it has a body, and no `impl` may override it or
restate it. With two declarations, C++ and C# use the static type's default
(giving one call two results depending on the static type) while Scala and
Python use dynamic defaults that generic callers and trait contracts cannot
know. The cost is that adding a parameter to an `impl`-provided trait method
edits every call.

| Rule | Reason |
|---|---|
| An argument for a parameter with a default can be omitted. | Adding a parameter edits one declaration instead of every call site (*parallel agents*) and replaces parameter-type overloads, option structs, and builders. |
| A default is a constant expression, evaluated once. | It is effect-free and costs one constant read: read-only parameters view it without allocating, while `mut` and `own` parameters receive a copy. |
| A default naming a type parameter is evaluated per instantiation. | `extra: Option[Item] = None` needs no named constant, and proofs reason about it from its expression and contracts. |
| The caller supplies the default. | Omitted arguments become ordinary arguments, so callees do not track presence and proofs read one value from one declaration. |

### Explicit type arguments

Rules: [Explicit type arguments](SPECIFICATION.md#explicit-type-arguments).

Explicit type arguments use the brackets of indexing, as in
`parse[Int64](text)`. Rust needs `parse::<i64>` because `<` is also the
less-than operator. Brackets have no such conflict. The kind of the name
before the brackets decides between the two readings, and the rules of
[Scope](#scope) keep that kind easy to see.

### Conditions

Rules: [Conditions](SPECIFICATION.md#conditions).

**A clause can hold for some instantiations, and then says which.** Whether
`List.collect` terminates depends on the cursor it is given, and a written
clause always holds, so the clause carries the condition:
`uses RunForever unless Source: FiniteCursor`. The alternative is a function
for each case, and then every generic caller needs one for each case too,
which is the function coloring problem. `uses Source.Uses` already passes on
the capabilities of the code that a function calls. A condition covers the
other case: a capability that the function's own code needs for some type
arguments only.

**Any capability may carry a condition on values (`uses X unless P`).** This
replaces `requires P` with a choice at each call site: prove `P`, or hold
capability `X`. The rule is uniform across capabilities, while each
capability's absence imposes its own obligations: without `Panic`, potentially
failing operations must be proven; without `RunForever`, loops and recursion
must be proven to terminate; without any other capability, calls using it
must be ruled out.

| Rule | Reason |
|---|---|
| A condition is a conjunction of trait bounds or of value expressions over arguments. | Type checking resolves bounds via `impl` lookup; the prover resolves value conditions. |
| A function whose `RunForever` has a value condition states no `time` clause. | `when` accepts only bounds, so no `time` clause could express where the function terminates. |
| A grant covers a value-conditioned capability as it covers the capability itself. | A dependency may call the function where the condition fails, so its manifest must grant the capability. |
| Calling a function with `uses X unless P` is never a type error. | Type checking cannot decide `P`; the prover obliges `P` whenever the caller lacks `X`. |
| A body with `uses X unless P` is proven both with `X` and under `P` without `X`. | Where `P` holds, the function promises not to use `X`, ruling out calls or panicking operations that require it. |
| Specifications may call functions with value-conditioned capabilities by proving their conditions. | Where the conditions hold the call is pure, keeping functions such as `text.byte(i)` usable in invariants and contracts. |
| `expect` uses `Panic unless self is Some(_)`. | Code that proves a value is `Some` calls `expect` without declaring `Panic`. |
| Trait methods take value conditions; an `impl`'s condition must be implied by its trait's. | Generic operators and conversions guard overflows like built-in types, and proving the trait's condition satisfies every `impl`. |
| An `impl` of a trait method with `uses X unless P` cannot use `X` unconditionally. | It would use `X` where `P` holds in callers without `X`. |
| A capability method takes no value condition. | `provide` chooses the implementation at run time, so a caller's proof could not constrain the provider's effects. |
| `when` takes no value condition. | `requires P ==> Q` and `ensures P ==> Q` already express conditional contracts. |
| Every function and loop clause takes a `when` condition. | Conditional contracts require conditional loop invariants and measures that call methods from the condition's bounds, such as `source.remaining()`. |
| A bound condition names only a type parameter or `Self`. | Associated types are not bounded directly in generic parameter lists. |
| Associated capability sets take conditions, as `uses` does. | A cursor adapter whose `next` loops over its source can drop `RunForever` when `Source: FiniteCursor`. |
| A conditional clause is checked with its bounds; the body is checked without them. | The body runs for every instantiation, while the clause describes only instantiations meeting its bounds. |
| Conditions follow `when` or `unless`. | `if` starts a statement on a new line, and `where` stays an error because Rust uses it for caller bounds (*LLM habits*). |

### Termination

Rules: [Termination](SPECIFICATION.md#termination), [Loops](SPECIFICATION.md#loops),
[Recursive types](SPECIFICATION.md#recursive-types).

**Running forever is a capability.** A function may run forever only where
its `uses` names `RunForever`, so every other rule is the capability check:
a function type without `RunForever` takes only functions that terminate,
and a specification, which uses no capability, calls only functions that
terminate. Koka tracks divergence as the effect `div` in the same way, and
Truss writes it as it writes every capability. The alternative is that a
function without a `time` clause may run forever. That default gives an
omitted clause two meanings: a function type that names a capability
parameter has to leave termination to the parameter, and the type of a
function that uses the parameter's capabilities and runs forever has no
written form.

**The recursion check follows every edge of the call graph.** A function
reaches itself by a direct call, and by passing code to a callee: by
naming a function as a value, by passing an `impl` where a bound needs one,
and by providing an `impl`, because the
code that receives the function or the `impl` can call back. If the check
ignored the code passed, a package could implement a trait with a method
that calls a generic function that calls the method back, and each
termination proof would assume the other, so a function without
`RunForever` could run forever. Every such cycle is visible within one
package, because Truss has no mutable state outside variables and because of
the next rule.

**A type cannot hold a terminating function that takes the type.** With
`type Knot(run: fn(Knot) -> Bool)`, a function that calls `knot.run(knot)`
calls itself, and no name in its code says so. Coq and Lean forbid this for
every function type, as strict positivity. Truss forbids it only for a
function type without `RunForever`, so
`type Button(on_click: (fn(Button) uses RunForever))` is legal.

**An associated capability set passes on whether an `impl`'s method runs
forever.** `Cursor.next` uses `Self.Uses`. A cursor over lines read from a
socket puts `RunForever` in its `Uses`, and a list's cursor does not, so
`skip` over a list's cursor terminates and `skip` over the socket's may
not.

**Structural recursion uses size-change termination.** Every cycle of calls
must pass some parameter a strictly smaller part of itself, without needing
a fixed parameter order, as in Agda and Isabelle. To supply
an induction hypothesis for proofs without an explicit `decreases`, the
prover constructs a lexicographic ranking from the size-change graphs
(following Krauss and Ben-Amram–Codish's SCNP) so mutual contracts cannot
prove one another circularly.

**Higher-order structural recursion relies on parametricity.** A generic
function is checked once for all type arguments and cannot fabricate values
of an unconstrained type parameter, so callbacks and trait methods receive
only parts of the arguments it was given. This reasoning stops wherever a
bound, callback, or type can produce fresh values of the type parameter, and
it relies on Truss having no specialization, downcasting, or runtime type
tests.

| Rule | Reason |
|---|---|
| Structural recursion needs no annotation; other recursion states `decreases`. | An explicit clause for non-structural recursion is more predictable than inferring arbitrary measures, as in Lean. |
| `decreases` is not tracked through callbacks passed to generic code. | Parametricity tracks sub-values, not arithmetic relationships between arbitrary measures. |
| Recursion through a derived or inherited trait method is rejected. | Neither declares a measure for the `impl`, and re-proving a trait's provided body per `impl` breaks modular verification. Writing the method in the `impl` supplies the measure. |
| Comparison-bounded `while` loops and `FiniteCursor` `for` loops have default measures. | Loops counting toward a bound (including `&&`-guarded bounds checks) default to the distance between bounds, as in Dafny, and `FiniteCursor` supplies `remaining()` once for every loop. |
| Explicit `decreases` measures are always checked, even with `RunForever`. | A written measure is a contract; declaring `RunForever` for one loop must not silently disable termination checks on other loops. |
| Default `while` measures and structural recursion are checked only without `RunForever`. | They are inferred from code that may intentionally loop indefinitely, such as rejection sampling. |
| A loop without a measure uses `RunForever`. | The capability check then covers unbounded loops uniformly across functions and lambdas. |
| Nothing implements `RunForever`. | A `provide` of it would let a function that does not declare `RunForever` run forever. |
| A function using `RunForever` has no `time` clause; under `RunForever unless C`, `time` requires a condition implying `C`. | A non-terminating function has no time bound; where `C` holds, it terminates and can be bounded. |
| A manifest grants `RunForever` to a dependency as it grants any other capability. | A dependency granted no capabilities terminates and has no external effects. |
| A capability method that waits for the world terminates unless it declares `RunForever`. | Waiting returns once the world answers; treating I/O waits as divergence would force `RunForever` onto nearly every I/O function. |

### Cost clauses

Rules: [Cost clauses](SPECIFICATION.md#cost-clauses).

A caller's cost is proven from the cost clauses of its callees, so an edit
to one function invalidates only the bounds of its dependents (*O(change)*).

**Amortized bounds are proven with potentials,** following Automatic
Amortized Resource Analysis (AARA). AARA is sound only for values that are
never shared: two references to one structure could each spend its
potential. Mutable value semantics guarantees that no value is shared, so
amortized bounds compose. A value's potential includes the potential of its
parts, so a push onto a list inside a list is paid for by the inner list.

**A caller with an amortized bound counts an amortized callee at its
bound.** The callee's bound already counts the change in the potential of
the values it changes, so the caller's proof never reads the potential of a
type that the caller does not define. The caller pays only for the
potential that its own code makes: the values it builds, the fields it
writes, and the results and changes of a callee that states only a plain
bound. A caller with a plain bound counts the potential that an amortized
callee may spend, which is none for a list that the caller creates empty.

**Potential is credit that a value owns.** That reading is what lets a
caller skip its callees' potential, and it holds only where the potential
follows ownership: `own` transfers it, `mut` lends it, and read-only access
touches none. So a view holds none, a `Plain` type holds none, since an
implicit copy would duplicate it, and a capability's provider, which no
caller can read, is lent to every call of the capability's methods.

**There are no expected-time bounds.** A hash map is O(1) only on average,
on the assumption that hashes behave randomly. No proof can promise that
against input chosen by an attacker, and proving expected bounds needs
logics that are still research. [Maps and sets](#maps-and-sets) bound the
worst case instead.

| Rule | Reason |
|---|---|
| A countable resource takes an exact bound, and time takes only `O(...)`. | Exact bounds verify counts such as one call per item; concrete time cannot be proven across machines. |
| `O(f)` bounds the cost for every input, not only asymptotically. | Limits are poorly suited to automated provers and misbehave for multi-variable bounds. |
| A bound can mention `result`. | Output-sensitive bounds cannot be stated otherwise. |
| The `time` of a generic function counts the methods of its bounds. | `O(self.length())` would be false for `List[String].contains`, where `Equal.equal` is not `O(1)`. |
| A type declaring a `cost potential` is not `Plain`. | An implicit copy would duplicate potential and let an amortized callee spend it twice. |
| A capability method's bound counts the change in its provider's potential. | Callers cannot inspect providers, so potential changes are checked in the `impl`, allowing stateful providers to state bounds. |
| `amortized` applies only to `O(...)` bounds on `time`, `allocations`, or `allocated_bytes`. | Potential is credit in time or memory; exact counts have no slack to borrow, and credit cannot pay for capability calls. |
| Higher-order functions bound allocations with `allocations(visit)` and `allocated_bytes(visit)`. | Combinators such as `Option.map` allocate what their callback allocates; without these terms, zero-allocation code could not call them without constraining every callback's type. |

### Function types

Rules: [Function types](SPECIFICATION.md#function-types).

A function type puts its clauses after its result, inside parentheses, as in
`(fn(Request) -> Response uses Database, Log cost time O(1))`. Truss has
whole clauses, not one or two effect keywords, so the clauses come in the
order they have in a definition, and the parentheses mark where they end.

A cost bound in a function type must be an integer literal. Type checking
compares function types without invoking the prover, and a field's type or
type argument has no runtime values in scope to name.

### Callback contracts

Rules: [Callback contracts](SPECIFICATION.md#callback-contracts).

| Rule | Reason |
|---|---|
| `requires` and `ensures` in a function type appear only on a definition's parameter. | Type checking compares stored function types without the prover. |
| A callee refers to a callback's postcondition via the relation `visit.ensures(...)`. | A callback using `Random` can return different results for one input, so treating it as a mathematical function in a formula would be unsound. |
| Every callback contract term resolves by one rule: a lambda's body, a named function's contract, or the caller's own term. | `time(visit)`, `allocations(visit)`, and `visit.ensures` behave uniformly with no per-term rules. |
| An `impl` method states its trait method's callback contracts clause for clause. | Callers through the trait prove the trait's callback contracts, so differing contracts would let the body assume unproven facts. |
| A law over a callback's answers is stated over `visit.ensures`, and contracts needing it use implication. | A callback that logs or panics on bad input still keeps the conclusion when it answers consistently, with no capability restriction. |

## Methods

Rules: [Methods](SPECIFICATION.md#methods).

| Rule | Reason |
|---|---|
| A method is defined in the package of its type. | A method is easy to find, and two packages can never add conflicting methods to one type. |
| Every call uses parentheses. | *Nothing hidden.* A reviewer can tell that `names.length()` runs code and that `point.x` reads a field. |

### Overloads by receiver mode

Rules: [Overloads by receiver mode](SPECIFICATION.md#overloads-by-receiver-mode),
[Method lookup](SPECIFICATION.md#method-lookup).

A method can be overloaded on the mode of `self`, and on nothing else. One
`enumerate` serves read-only, `mut`, and `own` loops, where Rust needs
`iter`, `iter_mut`, and `into_iter`.

**An overload set has one author.** The overloads of a name come only from
the type's own methods, from the methods that an `Array` has from `List`,
from the methods that an `impl` in the type's package writes, and from a
trait together with the traits it requires. `Array` and `List` are defined
in one package. If overloads were collected from every visible `impl`, a
package added to a build could capture an existing call.

**There is no overloading by parameter type.** It would cost three things:

1. Type checking would stop being local and fast. Swift's "expression too
   complex to type-check" errors come from overloads combined with literals
   that take their type from context, and Truss has such literals.
2. An overload added anywhere could change an existing call.
3. A reader could not tell which `process` runs in `process(item)`.

A trait with type parameters covers most uses of overloading:
`BigInteger.from(count)` selects an `impl` of `From[Source]` by the type of
`count`. It avoids all three costs, because the argument types are inferred
first, nothing is selected by the expected result type, and the candidate
`impl`s live in known packages ([Implementations](#implementations)).

## Statements and blocks

Rules: [Statements and blocks](SPECIFICATION.md#statements-and-blocks).

**Every value is used.** A statement whose value is not `Unit` is an error.
This one rule catches three mistakes:

| Mistake | Example |
|---|---|
| A dropped error | The `Result` of a write is ignored. |
| A call with no effect | `names.sorted()` is written where `mut names.sort()` was meant: the call is pure, and its result is discarded. |
| A misread line break | A line that starts with `-` begins a new statement, which leaves an unused value. |

Rust and Swift warn only for marked types or functions, so they catch only
those. A rule for every value needs no warnings and no attributes. It pushes
an API toward returning `Unit` when the result is usually not needed.

| Rule | Reason |
|---|---|
| Every variable is used, and every `match` arm is reachable. | Unused bindings and dead arms are usually typos, and these rules also catch a constant written as a bare name in a pattern ([Patterns](#patterns)). Parameters are exempt because trait implementations may ignore them. |
| Unreachable code is an error. | It is usually code left behind by an edit. The check uses types alone and ignores values; code after `todo` is unfinished, not unreachable. |
| Comparing a place with itself is an error outside specifications. | `x != x` tests for NaN in other languages but is always false in Truss, where every NaN equals every NaN (*LLM habits*). Any other self-comparison is redundant by `Equal` and `Ordered` laws. |

### Patterns

Rules: [Patterns](SPECIFICATION.md#patterns).

**A bare name in a pattern binds, and a constant is written with its module
or its type,** as in Python's `match`. In Rust a bare name is a constant if
one is in scope and a binding otherwise. Adding a constant to one file of a
module then silently changes the semantics of a pattern in another file, and
every binding in a pattern depends on the names of the module. In Truss, a
constant written as the bare name `limit` still compiles, as in Python, but
the binding matches every value. It therefore makes a later arm unreachable
or is itself unused, and both are errors. When a constant of the module has
the binding's name and type, both errors name it, and their fixes write its
path.

| Rule | Reason |
|---|---|
| A constant in a pattern must have structural equality. | Exhaustiveness and reachability compare constants by content; under float or custom `Equal`, distinct values such as `-0.0` and `0.0` would collide. |
| A variant is written under its type in an expression, and bare in a pattern. | The name shows its type, and two types can share a variant name. In a pattern the variant is resolved in the type of the scrutinee, as a method is resolved in the type of its receiver. |
| A float literal is not a pattern. | `-0.0 == 0.0`, so a pattern `0.0` would silently match both. A guard states which is meant. |

### `match`

Rules: [`match`](SPECIFICATION.md#match).

| Rule | Reason |
|---|---|
| `match state, event` matches several values with no tuple. | State machines are the main use of a match on a tuple. Patterns correspond to values by position only within one `match`, where the scrutinees and the arms are in view together. |
| Arms are separated by line breaks, as statements are. | *One spelling.* Rust makes the comma optional after a block arm. The cost is that a `match` does not fit on one line. `is` covers most one-line uses. |

### `is` and `let ... else`

Rules: [`is`](SPECIFICATION.md#is), [`let ... else`](SPECIFICATION.md#let--else).

`value is pattern` is a `Bool` expression. One construct covers conditions,
loops, specifications, and conjunctions with other conditions, where Rust
has three: `if let`, `while let`, and let-chains.

A name that `is` binds is in scope only where the test is known to be true,
so scope follows blocks. A binding that outlives the test is a
`let ... else`.

### Errors

Rules: [Errors](SPECIFICATION.md#errors).

A recoverable error is a value of type `Result`, and `?` returns it from the
enclosing function. `Panic` is for bugs ([Failure](#failure)).

**`?` never converts the error.** In Rust, `?` calls a `From` implementation
that is selected by type. The call is hidden, it can allocate, and it is a
known source of inference failures. In Truss every conversion is a written
call with a proven cost (*nothing hidden*):

```truss
let text = FileRead.read_text(file).map_error(ConfigError.Unreadable)?
```

The conversion stays short, because a variant with one field can be used as
a function. Each error also gets a name in the terms of its own function,
such as `Unreadable` or `Malformed`.

### Ranges and collection literals

Rules: [Ranges](SPECIFICATION.md#ranges),
[Collection literals](SPECIFICATION.md#collection-literals),
[Indexing](SPECIFICATION.md#indexing).

| Rule | Reason |
|---|---|
| A range with no start or no end appears only in brackets. | `0..` anywhere else would allow a `for` loop with no end. |
| Each collection has one literal form, `[a, b, c]` or `[key: value]`, which takes its type from its context. | *One spelling:* a collection that takes a literal has no `new()` and no `of(...)`. A map uses brackets because `{` starts a block. |
| A type takes a literal by implementing `FromElements` or `FromEntries`. | User collections get the same literal syntax as standard collections, just as indexing, `for`, operators, and tagged templates use prelude traits. |
| Distinct keys are the `requires` of `from_entries`. | A duplicate key is a failed proof for every map type. Letting the last key win would hide a mistake. A repeated element of a set drops nothing, so `from_elements` requires nothing. |
| A string cannot be indexed. | In UTF-8, byte `i` and character `i` differ, so code says which one it means. |

## Expressions

Rules: [Expressions](SPECIFICATION.md#expressions).

### Operators

Rules: [Operators](SPECIFICATION.md#operators).

**Precedence is a partial order.** Two operators have a relative precedence
only where languages agree on one, such as `*` over `+`. Every other
combination needs parentheses. An LLM trained on languages that disagree
cannot be trusted to remember one table (*LLM habits*).

| Rejected without parentheses | Disagreement |
|---|---|
| A bitwise operator or a shift beside any other operator | C puts `&` below `==`, so `flags & mask == 0` tests `mask == 0`. C, Rust, Go, and Swift order the bitwise operators differently from one another. |
| `&&` beside `\|\|` | The same risk: an author or a reader who misremembers the order gets a different condition. |
| `!` as the left operand of `is` | `not x is y` negates the test in Python, and `!x is T` negates the value in C# and Swift. |
| A chain of comparisons | `a < b < c` is a chained comparison in Python and a comparison with a `Bool` in C. |

| Rule | Reason |
|---|---|
| A range binds more loosely than arithmetic. | `0..count - 1` means `0..(count - 1)`. |
| `+=` exists, and `++` and `--` do not. | `a += b` evaluates the place `a` once, so a long place expression is not mistyped the second time, and an index is proven in bounds once. As expressions, `++` and `--` are confusing and rarely clearer than `+= 1`. |
| A compound assignment passes the old value to the operator as owned. | `matrix += other` can update in place, with no separate trait such as Rust's `AddAssign`. |

**An arithmetic operator calls a trait with a type parameter for its right
operand,** because times, geometry, and money need mixed types, as in
`instant + duration`. A comparison takes one type on both sides, because the
laws of `Equal` and `Ordered` relate a type to itself.

**An operator trait states the domain of its operation.** If `add` promised
a result for every pair of values, the `impl` for a fixed-width integer
would have to wrap or panic, and generic code could overflow with nothing in
its signature to show it. So `add` uses `Panic unless add_is_defined`, and
generic code carries the same obligation that an operator on a built-in type
carries: code without `Panic` proves it, and code with `Panic` panics where
it fails.

### Integers

Rules: [Integers](SPECIFICATION.md#integers).

Code for every integer width is written once, against the integer traits, as
Swift's extensions of `FixedWidthInteger` are. The traits are sealed, so
generic code over one is proven once for each built-in type, with that
type's range and bit width. For the same reason, a literal under such a
bound must fit every type that implements the trait.

**A conversion between built-in scalars is a method of the target type, not
an `impl` of `From` or `TryFrom`.** `Int64.from_integer(count)` uses
`Panic unless` `count` fits, and `Int64.try_from_integer(count)` returns a
`Result`. Each is one method of `FixedWidthInteger`, generic over the source
and proven for every pair of integer types, with one contract. Impls would
need one per pair. `From` and `TryFrom` are for conversions that involve a
library type, as in `BigInteger.from(count)`.

### Floats

Rules: [Floats](SPECIFICATION.md#floats).

**Float equality is lawful.** IEEE 754's `NaN != NaN` breaks reflexivity,
and Truss proves the laws of `Equal`. So every NaN equals every NaN, and NaN
is ordered after every number.

| Option | Consequence |
|---|---|
| IEEE 754 comparison as `==` | Floats cannot be sorted, used as map keys, or compared by a derived `Equal`. |
| No `Equal` for floats | A `Point` of floats cannot derive `Equal`. |
| Lawful `==`, with `ieee_` comparisons beside it | A lawful comparison costs a few instructions more, which can matter in a hot loop. The `ieee_` comparisons are the exact, single-instruction alternative. |

**Float results are the same on every platform** (*determinism*). Functions
such as `sin` and `exp`, and the conversions between floats and text, are
implemented in the standard library, as Java's `StrictMath` is. The
platform's C library gives results that differ between systems. A cached
test result therefore holds on every machine, and a value computed at
compile time equals the value in the compiled program.

## Failure

Rules: [Failure](SPECIFICATION.md#failure).

Running out of memory and overflowing the stack can panic in any code,
because no language rules them out.

**In code that has `Panic`, an integer operation that fails panics.**
`uses Panic` declares that the function may crash, so the signature already
says what a caller needs to know. A call to a function that panics on bad
input is not marked at the call site either. Writing
`checked_add(...).expect(...)` at each operator adds only a message, and the
panic already names the failure and its location. Code without `Panic`
proves the operation, and its release build checks nothing.

| Rule | Reason |
|---|---|
| Code using `Panic unless C` proves its integer operations where `C` holds. | Declaring `Panic` for one `expect` then does not disable overflow proofs for instantiations that never panic. |
| A lambda with inferred capabilities takes `Panic` for integer operations if its enclosing code has `Panic`. | A lambda passed to `map` need not prove what its enclosing function does not, while a lambda matching a `Panic`-free function type still proves every operation. |
| Indexing, slicing, and `unreachable` are proven even when `Panic` is available. | Indexing and slicing use `requires` preconditions, and `unreachable` asserts the point cannot execute. Deliberate crashes call `Panic.crash`. |

**A panic cannot be caught.** Code that caught a panic could hold a value
whose invariant was broken partway through an update. A program that must
keep running proves that it cannot panic instead: a server requires a
handler type without `Panic`, so no request can end the process. If the
process fails anyway, a supervisor restarts it.

## Capabilities

Rules: [Capabilities](SPECIFICATION.md#capabilities).

A function without `uses` is pure. Two goals rest on that rule:

- **Deterministic tests.** A test provides fakes of files, clocks, and
  networks, so its result is the same on every run and is cached
  ([Tests](#tests)).
- **A confined supply chain.** A dependency has only the effects that its
  signatures allow, which limits the damage that a compromised package can
  do ([Grants](#grants)).

**A capability method returns to its caller once, unless its result type
is `Never`.** A capability call therefore compiles as a function call, Truss
needs no stack unwinding, and no computation is abandoned with a value half
updated. `Panic.crash` returns `Never` and ends the program, so no code
observes the values it abandons. An early exit goes through `Result` and
`?`, where each step is written. For the same reason there is no `exit`.

**A view never crosses into or out of an implementation.** A caller cannot
see which implementation its call reaches, so it cannot know whether a view
that it passed is still held. A view of an implementation's storage would
dangle when a later call replaced that storage.

**Narrowing is ordinary code.** An implementation of a capability can check
each call and pass it to the next provider out. The code that makes the call
cannot tell that the capability was narrowed. A signature and a narrowing do
different jobs: a signature limits which capabilities code has, and a
narrowing limits the reach of one capability.

| Rule | Reason |
|---|---|
| A callback uses capabilities only through a capability parameter. | One rule stays true: no `uses` means pure. A callback is pure by default, which is the safe default for code that runs in parallel. |
| OS intrinsics use `System`, an un-implementable standard-library capability. | Purity holds inside the standard library too: an intrinsic like `read` cannot be treated as a pure logic function by the prover, and no `provide` can forge it. |
| Providing a type provides every capability that the type implements. | A type that narrows both reading and writing cannot leave one of them unnarrowed by mistake. |
| A capability `impl` can declare `uses`, which `provide` requires. | Capabilities layer without inheriting: `ReadDatabase` can be implemented via `NetworkClient` at `provide`, while a dependency granted `ReadDatabase` cannot reach the network. |

### Standard capabilities

Rules: [Standard capabilities](SPECIFICATION.md#standard-capabilities).

The standard capabilities are fine-grained where trust differs: a config
loader that has only `FileRead` cannot delete anything.

**Opening a handle and using one are separate capabilities,** for three
reasons:

1. If the methods of a handle required the capability that opened it,
   reading a connection would need `NetworkClient` or `NetworkServer`, and a
   request handler would hold the power to open connections of its own.
2. One capability for every handle, `Handles`, lets files, connections, and
   pipes implement the same `Reader` and `Writer` traits.
3. A handle is a token, and the provider of `Handles` decides the result of
   a read, so a test can simulate a file or a network.

### `main`

Rules: [`main`](SPECIFICATION.md#main).

`main` gets exactly the capabilities that it declares, so its signature
states every effect of the program. Its arguments are a parameter, so a test
can call `main` with fake arguments and fake implementations.

### Grants

Rules: [Grants](PACKAGES.md#grants).

A signature does not limit a dependency whose caller already holds the
capability. If a package uses `NetworkClient` and calls `json.parse`, a new
release of `json` could start using the network, and the package would still
compile, because it has the capability to pass along. So a manifest grants
each dependency its capabilities.

| Rule | Reason |
|---|---|
| Every dependency has a grant, the project's own packages included. | Much of a project's code is written by LLMs, and not all of it is reviewed, so the limit matters for the project's own code as it does for a stranger's. |
| No tool adds a grant. | Giving a package more capabilities is always a line in a manifest that a reviewer sees. |
| A grant is checked wherever a dependency's code is named, not only at calls. | Otherwise an ungranted package could have its `impl` invoked by a caller that holds the capability. |
| A package needs a grant even for a capability that it defines. | The provider of the capability decides its behavior. |
| The lock file records the capabilities that each package holds. | An upgrade deep in the dependency graph that gives a package the network shows as a changed line. |
| Nothing in a package runs when it is fetched or built. | Install scripts, build scripts, and procedural macros execute dependency code with full developer access. Compile-time evaluation is pure, and users never run dependency external tests. |

Grants need no rule for transitive dependencies. The `uses` of a function
includes every capability that its callees use, so a package cannot pass its
own dependencies more than it holds. A new release cannot give a function
that is already called more capabilities unnoticed: each caller's `uses` must
name them, so the upgrade fails to compile until the caller's author adds
them.

## Parallelism

Rules: [Parallelism](SPECIFICATION.md#parallelism).

Parallelism in Truss is deterministic: a `parallel` block has the result of
running its branches in order.

**A `parallel` branch uses no capability except `Panic` and `RunForever`,
and only where the enclosing function has it.** Two branches calling a
stateful capability provider would race and depend on scheduling order.
Because nothing can `provide` `Panic` or `RunForever`, neither introduces
shared mutable state, while restricting them to the enclosing function's
signature preserves guarantees such as panic-free server handlers
([Failure](#failure)). A function containing `parallel` stays pure, so its
tests are cached; branches that need other capabilities use
[concurrency](#concurrency).

| Rule | Reason |
|---|---|
| A place that one branch mutates is used by no other branch. | The same disjointness rule that forbids `swap(mut first, second: mut first)` prevents data races across branches. |
| The input decides where a computation is split, never the number of cores. | Results are independent of hardware: a parallel float sum produces the same bits on every machine (*determinism*). |
| A branch cannot exit the block early. | Pure branches cannot be cancelled, so early exit would have to abandon or wait for discarded work. |

## Concurrency

Rules: [Concurrency](SPECIFICATION.md#concurrency).

Concurrency is doing several things whose order is not fixed, such as
serving connections, or waiting for a reply and a timer at once. The
behavior of such code can depend on the order of events, so concurrency is
an effect: code that does it declares `uses Tasks`.

A `concurrent` branch follows the rules of a `parallel` branch, except that
it may use capabilities and exit the block, so the rule about places
prevents data races here too.

**A task never outlives the block that started it.** This is structured
concurrency, as in Trio's nurseries. A branch can therefore read the places
around it, with no lifetimes.

**A call blocks, and there is no `async`.** Code waits by calling a
capability method that returns when the result is ready. `uses` already
separates code that can wait from code that cannot. A second marker for the
same fact, such as `async`, would split functions into two kinds that cannot
easily call each other.

Blocking calls also leave the scheduler free. Every call that waits is in the
standard library's capability implementations. The runtime can therefore give
each task a thread, or switch many tasks on a few threads, with no change to any
code.

**Cancellation is an error value.** In a cancelled task, a call that would
wait returns a value that says it did not finish, and `?` propagates that
value. A cancelled task therefore ends by returning, along a path that is
written in its code. An exception raised at the call, or a computation
dropped at the `await` it had reached, would abandon the computation
partway, which Truss never does. A timeout and a race need no feature of
their own: each is two branches, and the first to return cancels the other.

### Shared state

Rules: [Shared state](SPECIFICATION.md#shared-state).

**State that tasks share lives in a capability implementation,** because two
tasks cannot share a variable that either mutates. `uses Sessions` then
marks every function that can reach a shared table of sessions.

**A `mut` implementation is a monitor.** Within one call, nothing else
mutates the state. Between two calls, anything may. The prover never models
the state of an implementation, so no proof assumes that the state is
unchanged between calls.

**These monitors cannot deadlock.** The methods of an implementation call
only capabilities that are provided outside it, so every task acquires locks
in one order, from the innermost implementation outward. A callback that
uses a capability could acquire a lock out of that order, so a method of
such an implementation takes no callback that uses a capability. `Panic`
and `RunForever` are exempt: no `provide` implements either, so a callback
that uses only them acquires no lock.

**A mutex is not a value.** Locking a mutex mutates a read-only place, which
mutable value semantics rules out, and two tasks that lock two mutexes in
opposite orders deadlock.

A data race cannot occur, but a task can still wait forever, for a message
that no task will send.

**A test of concurrent code is deterministic.** A test's `Tasks` runs one
task at a time, chosen by a seed, and switches tasks only at capability
calls. Tasks share no mutable memory, so the interleavings of those calls
are the only interleavings. A race is then a failure that one seed
reproduces, not a flaky test. A test's clock advances when every task waits,
so a test of a timeout takes no real time.

## Strings

Rules: [Strings](SPECIFICATION.md#strings).

| Rule | Reason |
|---|---|
| Strings have no concatenation operator. | `+` stays numeric, and each allocation is written as an interpolation or a call (*nothing hidden*). |
| Adjacent literals do not join. | A missing comma in `["a" "b", "c"]` would silently merge two elements. |
| A `String` holds well-formed UTF-8. | Prevents overlong-encoding bypasses and slicing mid-character; every reader decodes the same characters. |
| The model of text is its bytes, and an offset counts bytes. | Byte-offset slicing is `O(1)` and matches stored bytes directly; character offsets require scanning. |
| Bytes become text only through validation, at run time or in a proof. | `from_utf8` and `from_utf8_lossy` check bytes at run time; `from_valid_utf8` requires `utf8.is_valid` at compile time with zero runtime cost. |
| A lossy conversion replaces each maximal subpart of an ill-formed sequence with one U+FFFD. | Matches Unicode and WHATWG decoding, so bytes (including OS file names) decode identically to browsers. |

### Tagged templates

Rules: [Tagged templates](SPECIFICATION.md#tagged-templates).

A tagged template keeps its literal text separate from its interpolated
values, which makes an injection attack impossible by construction:

1. Only the compiler creates literal text, so text produced at run time
   never passes as trusted query text.
2. Each interpolated value is converted to the tag's `Interpolation` type, so a
   value with no meaning in SQL is a type error.
3. An API takes the type of the template, not `String`, and `SqlQuery` is
   opaque, so other packages cannot construct one.
4. An unsafe case is explicit, such as `SqlQuery.from_trusted_text`, which
   is easy to find in review.

| Rule | Reason |
|---|---|
| The tag is a type. | The tag names the type of the result. |
| Malformed literal text is a compile error. | A tag checks literal text via `is_valid_template` (required by `from_template`) using `assert ... by evaluation`, so construction cannot fail at run time. |
| A tagged template desugars to a constant, an `assert ... by evaluation`, and a `from_template` call. | It needs no separate ownership, verification, or runtime rules beyond those three constructs. |
| A check cannot read anything outside the code, such as a live database schema. | A build has no capabilities. |
| A character and a byte use tagged-template syntax: `Character"é"` and `UInt8"\n"`. | Avoids a second lexer rule and a second set of escapes. |

## Traits and laws

Rules: [Traits and laws](SPECIFICATION.md#traits-and-laws).

**A provided method states its result in the trait's `ensures`, and an
override keeps it.** `Equal.not_equal` ensures `result == !self.equal(other)`,
so `a != b` always means `!(a == b)`, the prover reasons from the trait
alone, and generic code knows the result through a bound. A type can still
override a provided method with a faster one. This covers most uses of
specialization, with no overlapping `impl`s.

**An `impl` can promise more than its trait:** a stronger postcondition.
`Index` can then say nothing about the lent part, while the `impl` for
`List` says which element it is.

**An `impl` method keeps its trait's exact precondition.** It may restate
the precondition in the type's own terms (such as `key < self.length()` for
`Index`'s `self.contains_key(key)`), provided each implies the other.
Disallowing weaker preconditions ensures every trait postcondition, cost
clause, and restated clause holds for every call the method accepts.

**A trait can promise more about a method of a trait it requires.**
`FiniteCursor` restates `Cursor.next` with an `ensures` that `remaining()`
decreases. The author of `Cursor` did not anticipate it and need not: any
package can define a trait that strengthens the contract of another
package's trait, and implement it for the types whose `impl` of that trait
the package writes. This is specification inheritance: a subtype adds a
specification case to a method, and the method's implementation meets
every case.

**Restated trait clauses are proven by the underlying `impl` method's body.**
Verifying them together with the method's own contract keeps one set of
assumptions (precondition, `Panic` condition, and dependencies) instead of
maintaining a separate proof context.

| Rule | Reason |
|---|---|
| A restating trait can be implemented only in the package that writes the required trait's `impl`. | Proving added clauses requires the method body, and modular verification never inspects another package's bodies ([Versions](#versions)). |
| A conditional `impl` of a restating trait adds its clauses under the `impl`'s bounds. | `Skip`'s `next` proves decreasing `remaining()` under `Source: FiniteCursor`, matching a `when` clause. |
| A restated method adds only `ensures` and `cost`, and has no body. | Callers through the required trait keep their obligations, and a body would give one method two implementations. |
| A trait can require other traits. | Laws can then span traits: `Ordered` requires `Equal` so `agrees_with_equal` relates `compare` to `==`. |
| `Hash.hash` returns the updated `Hasher` instead of mutating it. | Specifications cannot call functions with `mut` parameters, so returning `Hasher` lets `agrees_with_equal` state that equal values hash alike. |
| A type has one `impl` of each trait. | Two traits that both require `Equal` share that `impl`, preventing the diamond problem. |
| An `impl` method restates its trait method's signature. | The method body and every call are checked against the same types. |

### Implementations

Rules: [Implementations](SPECIFICATION.md#implementations).

| Rule | Reason |
|---|---|
| Every `impl` is written out for its type, and no two overlap. | A blanket `impl`, which covers every type that meets a bound, makes it hard to tell which implementation applies. |
| An `impl` lives in the package of its trait, of its type, or of a type that the trait's arguments name. | This is Rust's orphan rule, simplified. Packages cannot depend on each other in a cycle, so only one package can name the trait and all the types, and an `impl` has one possible home. |

### Associated types

Rules: [Associated types](SPECIFICATION.md#associated-types).

An associated type is chosen by each `impl`, and a type parameter selects
the `impl`. Truss needs both: associated types for `Index` and the
collections, and type parameters for `From` and the operators.

### Associated capability sets

Rules: [Associated capability sets](SPECIFICATION.md#associated-capability-sets).

A trait can leave a set of capabilities to each `impl`. Otherwise
`Cursor.next` would use no capability in every `impl`, and a cursor that
reads a file could not be passed to `zip` or `to_list`. Swift's
`AsyncIteratorProtocol` leaves its error type to each implementation in the
same way.

### Equality

Rules: [Equality](SPECIFICATION.md#equality).

**Only equality that is identity lets the prover substitute.** From `a == b`
the prover concludes `f(a) == f(b)` only when equal values are `identical`,
so that no function can distinguish them. Four kinds of equality are not
identity:

| Equality | Reason |
|---|---|
| A hand-written `Equal` | It promises only an equivalence relation. |
| Float equality | `Point(x: 0.0, y: 0.0) == Point(x: -0.0, y: 0.0)`, and `1.0 / x` distinguishes the two. |
| `String`'s equality | Two equal strings can differ in `capacity()`. |
| The equality of an opaque type, outside its package | It would depend on fields that other packages cannot see. |

### Deriving

Rules: [Deriving](SPECIFICATION.md#deriving).

| Rule | Reason |
|---|---|
| Deriving is opt-in. | An `Equal` on a public type is a promise to its users, and structural equality is wrong for some types, such as a set stored as an unsorted list. |
| A derived `Ordered` or `Hash` requires a derived `Equal`. | Field-by-field `Ordered` and `Hash` agree with derived `Equal` by construction, whereas a hand-written `Equal` (such as an unsorted-list set) would violate their laws. |
| One derived `Serialize` serves every format. | Its methods are generic over a `Serializer`. A type that needs other field names writes the `impl`, because Truss has no attributes. |
| Every type has debug output, with no derive. | The test runner can show any value. Text for people goes through `Display`, which is written by hand, because a structural dump is rarely fit for a user. |

### Method lookup

Rules: [Method lookup](SPECIFICATION.md#method-lookup).

| Rule | Reason |
|---|---|
| A trait method needs no import. | A forgotten import is a common error in the languages that need one. |
| A method call finds only traits from the standard library, the calling package, and its manifest dependencies. | An edit deep in the dependency graph cannot break a distant call. |
| Inaccessible methods are filtered out before overload selection. | Adding or renaming a private or `internal` method cannot break callers outside its scope, though one call can resolve differently inside and outside that scope. |
| Two candidates for one name are an error, never a silent choice. | Unlike Rust, where inherent methods shadow traits, adding a method never silently changes an existing call; it either succeeds or reports both candidates. |
| An `Array` has the methods of `List` for its element type. | `Array` converts to a range of its elements, avoiding duplicated forwarding methods and re-proven contracts. |
| An `Array`'s own method hides the `List` method of the same name and mode. | `Array` can specialize for a constant length, and both types live in one package. |
| Naming a trait method as a value produces the lambda that calls it. | It inherits the method's dispatch, capabilities, contracts, and costs uniformly. |

### Dispatch

A call of a trait's method is dispatched statically: the `impl` is known
where the calling code is compiled. No type hides the type of a value behind
a trait, as Rust's `dyn Trait` and Go's interface values do.

| Need | Use |
|---|---|
| One type, known at the call site | A generic parameter with a bound |
| A closed set of alternatives | A sum type |
| An open set, mixed in one collection | A sum type that the program declares, which implements the trait with a `match`. A library that stores the values takes the sum type as a type parameter. |
| An implementation chosen when the program runs | A capability and `provide` |
| A callback | A function value |

| Rule | Reason |
|---|---|
| No type hides a value's concrete type behind a trait. | A whole program has a closed set of types, which a sum type states explicitly: `match` is exhaustive, each arm uses its `impl`'s full contract, and nothing allocates. |
| The sum type is written by the program, not derived by the compiler from the `impl`s. | Adding an `impl` would otherwise change the layout of a type in code that names neither. |

Every other feature would also need a rule for a value of a hidden type:
whether it is a view, whether it is `Copyable`, which capabilities its
methods use, and which of them can be called at all. The cost of leaving it
out is a type parameter on each library type that stores such a value.

## Tests

Rules: [Tests](SPECIFICATION.md#tests).

**A test runs only once its proofs pass.** A failed proof is an error, as a
type error is, so `truss test` and `truss run` stop at it, and a change
cannot pass its tests while its proofs fail. A proof that is not finished
holds a `todo`, which `truss holes` lists and a release build refuses, so a
deferred proof is written in the code. A test build still inserts a
run-time check at every primitive operation that can fail, so a proof hole
or a prover bug stops a test at the operation instead of causing undefined
behavior. A check that fails behind a hole names the operation, which tells
an agent that the unfinished proof covers a real bug and not a prover that
needs a hint. A test build checks every operation, proven or not, so a test
result does not depend on the state of any proof.

**No clause is evaluated at run time.** Evaluating a `requires` would pay
for its proof a second time, at the cost of the clause: a test build would
make `binary_search` linear by checking that its list is sorted. Each check
in a test build takes constant time.

| Rule | Reason |
|---|---|
| A test with `uses` is external: it gets real implementations and is never cached. | Its result depends on the world, and any isolation (such as a scratch directory) is written explicitly via narrowing. |
| A test declares `Panic` and `RunForever` as a function does; a test declaring only those is deterministic. | Neither panics nor non-termination depend on external state, so the result stays cacheable. |
| A test cannot expect a panic. | Panics are bugs, not expected behavior (which uses `Result`). Invalid preconditions fail at compile time; testing a crash runs the binary through `Processes`. |

[Shared state](#shared-state) explains how a test of concurrent code stays
deterministic.

## Proofs

Rules: [Proofs](SPECIFICATION.md#proofs).

**Verification is modular.** The prover knows another function by its
signature, and reads a body only in the cases that
[Bodies and contracts in proofs](#bodies-and-contracts-in-proofs) lists.
Each proof therefore reads little code, which keeps proofs stable and
proving O(change).

**Proof checking is deterministic.** The version of the solver is pinned,
and its limits are counted in steps, never in wall-clock time. A proof that
passes once keeps passing, and a slow machine never fails a proof that a
fast machine passes. Solver-based tools are known for proofs that break
after an unrelated edit, and Truss is designed against that instability from
the start.

| Rule | Reason |
|---|---|
| Each obligation goes to an automated solver, as in Dafny. | A programmer writes a proof only where the solver fails. |
| A proof is written in the language's own syntax: calls, `match`, `if`, and `assert`. | Programmers and LLMs already know that syntax. |
| Universal introduction is a theorem call inside a quantifier's body. | The quantifier states the conclusion directly, avoiding a second statement form (*one spelling*). |
| A proof is a result of its own. | An edit to a proof re-checks proofs, with no rebuild of the program and no rerun of tests. A reviewer trusts a checked proof without reading it, and reads only signatures. |
| There is no `assume`. | A missing proof that an addition cannot overflow would allow a failure that the signature does not show. A claim that is not ready is left out of the signature. |

### Bodies and contracts in proofs

Rules: [Bodies and contracts in proofs](SPECIFICATION.md#bodies-and-contracts-in-proofs).

**Proof circularity is rejected using a static dependency graph.** A
definition's proof depends on its callees, functions called by its own or
its trait's contracts, types whose values it uses, and (for a type)
functions called by its invariant. Checking acyclicity on these
signature-level edges keeps circularity detection modular
([Circular proofs](SPECIFICATION.md#circular-proofs)).

**Two contracts cannot call each other's functions.** Even when both clauses
are true, tracking dependencies per contract rather than per clause cannot
distinguish a sound pair from a mutually circular pair that proves each
other's postconditions. Facts relating two functions (such as `Set.count`
and `Set.element`) are instead stated as a separate theorem that neither
contract calls.

**The laws of an `impl` for a recursive type are proven by induction on
value size.** Structural equality on `type Tree(value: Int64, children:
List[Tree])` calls `List`'s `equal`, whose laws depend on `Tree`'s. The
cycle is sound because each law assumes the laws only for strictly smaller
parts (Dafny's automatic induction extended across `impl` cycles), relying
on parametricity ([Termination](SPECIFICATION.md#termination)) for generic
containers.

| Rule | Reason |
|---|---|
| A contract cannot call a function whose proof depends on it, outside recursion. | Proving a clause assumes the contracts of its calls, so a non-recursive cycle would let a false `ensures` prove itself. Recursion is ordered by a measure. |
| An `impl` method depends on functions called by its trait's and restating traits' contracts. | The method assumes the trait's `requires` and proves restated clauses, so omitting those edges would allow indirect cycles. |
| A generic type instantiation is rejected where its invariant calls a function depending on the user. | A generic type's own check sees no concrete `impl`, so cycles through bounded methods are caught at instantiation, tracking only methods the invariant actually calls. |
| Generic type dependencies follow fields, entering each type once per field chain. | A value satisfies its fields' invariants; to bound non-regular recursive types like `Nested[List[Element]]`, a repeated type falls back to all methods passed to its bounds. |
| An `impl`'s law proofs depend on the functions those laws call. | Without that edge, mutually dependent traits such as `Equal` and `Ordered` could prove false laws from each other. |

**A caller's proof reads the contract of its callee, never its body.** A
function whose body is its definition, such as `is_sorted`, states the body
in its `ensures`:

```truss
fn is_sorted(items: List[Int64]) -> Bool
  ensures result == (forall index in 1..items.length() => items[index - 1] <= items[index])
```

The dependency is then in the signature, where a reader sees it, and an edit
to the body re-proves that function alone. Verus knows an `exec fn` by its
contract in the same way. Truss needs no second function, for specifications
only, to state the definition.

**Closed facts that the solver cannot derive use `assert ... by evaluation`.**
Like Lean's `native_decide`, it evaluates a closed constant expression when
checking code, which handles computed data such as verifying that a lookup
table is sorted. Making evaluation explicit avoids letting a compatible patch
release of a dependency break proofs at sites that never opted into
evaluation. Its condition follows the same pure-expression rule as constants
and defaults.

| Rule | Reason |
|---|---|
| Trait and `impl` methods are also known only by their contracts. | Editing a provided or `impl` body never changes facts callers rely on; it re-proves only that method and its `impl`'s laws. |
| A clause applies only where every name it mentions is visible. | An `ensures` reading fields of an opaque type holds inside its package and nowhere else, preserving encapsulation in proofs. |
| `modifies` is explicit and never inferred from the body. | Inferring frame conditions would make callers' proofs depend on callees' bodies, breaking modular verification and compatible upgrades. |
| `modifies` names the parts that change, not the parts that are kept. | Adding a field to a type then defaults to unchanged in existing functions, matching Boogie, Dafny, and ACSL. |
| `modifies` belongs to a function, never to a type's field. | A generic function such as `replace[T](target: mut T, value: own T)` replaces any value without knowing its fields, so per-field immutability would break modular generic proofs. |
| Public `requires` and `cost` name only public definitions; `ensures` may name private functions. | Callers in other packages must see `requires` and `cost`, while package-private `ensures` help internal callers. |
| Evaluated constants are trusted explicitly at their declaration. | The declaration marks where a proof depends on compiled code rather than a contract, and tooling reports proofs that rely on evaluation. |
| A function cannot assert facts about itself or its own constants by evaluation. | The proof would otherwise prove its own `ensures` from an evaluation that assumes it. |
| A bit-level fact is requested with `assert ... by bit_vector`. | Bit-blasting is slow on most queries, so only the assertion that asks for it is proven that way, as with Verus's `by (bit_vector)`. |
| A quantifier over a range or a collection is also an expression in code. | The binder carries its range, so the body may rely on it. The standard library therefore has no `all` or `any` methods, and a test of every element has *one spelling*. |

### Writing specifications

Rules: [Writing specifications](SPECIFICATION.md#writing-specifications).

| Rule | Reason |
|---|---|
| A function called in a specification must be pure (or have value-conditioned capabilities proven at the call). | Functions that may diverge or crash have no well-defined mathematical value and would make the logic unsound. |
| A specification is read left to right. | `index < items.length() && items[index] > 0` is well defined. |
| `==>` exists. | "If this holds, then that holds" is the commonest form of a specification, and `!a \|\| b` hides it. `==>` binds more loosely than `&&` and `\|\|`, as in Dafny. |
| Integer arithmetic in a specification is exact. | A specification cannot have an overflow bug, and `decreases high - low` can be negative, which is the case that the prover must rule out. |
| An `Integer` converts implicitly where a built-in integer is expected. | The obligation that the value fits is proven either way. |
| A function for specifications has no keyword. | Its signature already mentions a type that exists only in specifications. |
| Float arithmetic in a specification follows IEEE 754. | Exact real arithmetic would describe results that the hardware does not produce, so such a contract could never be proven. |

**A type gives its value to specifications as a mathematical model.** A
contract about a whole collection needs a value to state it in. Stated with
`length()` and indexing alone, "`push` appends an element" takes a
quantifier in every clause, and a collection's own `Equal` may be
hand-written and so not identity. The prelude therefore has mathematical
collections that exist only in specifications, such as `Sequence`, and a
type gives its value in their terms through the trait `Model`. `List.push`
then ensures `identical(self.model(), old(self.model()).append(item))`.

| Rule | Reason |
|---|---|
| The equality of the mathematical types is identity. | The prover substitutes through a model where the collection's own `Equal` is hand-written. |
| An opaque type has a model. | Other packages reason about the type through its model, without its fields. |
| `identical(a, b)` is distinct from `==`. | Generic contracts need identity without requiring `Equal`, and custom `Equal` (such as on an unsorted-list set) is an equivalence relation rather than identity. |

### What proofs do not model

Mutable value semantics lets every proof treat a value as a value, so the
prover models no memory and no time. Each feature below would need a model
of one, so the language leaves it out, and adding it would change every
proof.

| Not modeled | Reason, or the section that gives it |
|---|---|
| Capability state across calls (e.g., a monotonic counter or channel message order) | Modeling cross-call state requires ghost state or tracked permissions, as in Verus or Iris. Truss proves only each shared type's invariant across individual updates ([Shared state](#shared-state)). |
| Stored `mut` access: a cursor over mutable elements, a returned mutable view, or a record that holds one | [Views](#views): `mut` access is never stored. |
| Code that runs after a lend | [Lending methods](#lending-methods) |

## Unfinished code

Rules: [Unfinished code](SPECIFICATION.md#unfinished-code).

The API of a package can be designed before it is implemented, with `todo`
in place of an expression, a body, or a type definition.

| Rule | Reason |
|---|---|
| Code with a `todo` is type-checked and proven. | A caller's contracts are proven before its callees exist. |
| A release build refuses a program that can reach a `todo`. | A `todo` that panicked when reached would be a failure that the signature does not show. |
| Reachability follows proof dependencies, including contracts and trait laws. | Release builds omit run-time checks, so reaching code proven from an unproven contract or law `todo` would allow undefined behavior. |
| A test that reaches a `todo` is incomplete, not failed. | Tests can be written first. |

## Debug output

Rules: [Debug output](SPECIFICATION.md#debug-output).

`echo expr` shows a value from pure code, with no `uses`.

| Rule | Reason |
|---|---|
| Proofs and cost clauses read `echo expr` as `expr`. | Adding an `echo` never changes whether code compiles or verifies. |
| A release build refuses a program that can reach an `echo`. | `echo` cannot ship, which makes it safe to allow without `uses`. |

## Modules and visibility

Rules: [Modules and visibility](SPECIFICATION.md#modules-and-visibility).

| Rule | Reason |
|---|---|
| `use` imports a module, never a name. | Every name from another module shows its origin, and two modules can both define `ParseError`. |
| There are no import aliases. | An alias would let one definition go by different names in different files. |

### Module paths

Rules: [Module paths](SPECIFICATION.md#module-paths).

**A module is a directory, and its files share one namespace,** as the files
of a package do in Go and the files of a module do in Swift. A file names
the definitions of the module's other files as it names its own, so
splitting a module into files is a choice of layout and costs no prefixes.
Where each file is a module and an import brings in only a module, a program
of several files writes a prefix at every use of its own code. Each file
keeps its own `use` lines, so a file shows the modules that it depends on.

| Rule | Reason |
|---|---|
| Every path starts with a package name, even inside the package. | A path is written the same everywhere and is found by a text search. A relative path gives one module a different spelling at each place that names it. |
| Modules can depend on each other in a cycle. | Dependencies are tracked between definitions, not between files. |
| `.` separates every name of a path: a module's, a type's, and a value's. | Agents predict `.`, which Go, Python, Java, and Swift write for a module, and `:` is left to labels, fields, and map entries, so a call's labels do not look like its paths. |
| A module's definitions, submodules, and imported modules cannot share names. | Files in a module share one namespace; disallowing precedence rules prevents a new definition in one file from silently rebinding a path in another. |
| Ambiguity between a module definition and a package name is an error at the path, not the definition. | Rejecting the definition would let adding a dependency break existing local names. |

### The prelude

Rules: [The prelude](SPECIFICATION.md#the-prelude).

The prelude holds the names that nearly every program needs. It is the same
in every file, so `List` or `Result` means one thing everywhere.

| Rule | Reason |
|---|---|
| No definition can have a prelude name. | A prelude name always means one thing, so the prelude includes only pervasive types such as `Path` and omits common user names such as `Pair`. |
| Every prelude name is `UpperCamelCase`. | A prelude name never conflicts with a variable or a function. |
| The prelude changes only with a language version. | A new prelude name can conflict with a type that a package defines. |

### Visibility

Rules: [Visibility](SPECIFICATION.md#visibility).

A definition is private to its module unless it is declared `internal` or
`public`, so the modular choice is the default. A public signature cannot
mention a private type, because other packages could never name the type.

**A `public opaque type` exposes its name and hides its fields,** for three
reasons:

1. Control over construction. Some types are safe only if other packages
   cannot construct them, such as `SqlQuery`, whose text must come from
   source literals.
2. Protection of low-level internals, such as the pointer and the capacity
   inside `List`.
3. Freedom to change the representation. A compatible release may change
   everything inside an opaque type ([Versions](#versions)).

The fields of an opaque type are accessible throughout its package, not only
in one file, because the methods of a type can live in any file of the
package.

**An `internal` definition that nothing in its package uses is an error,**
as an unused variable is. No other package can call it, so it is dead code,
and it keeps alive the code it calls. **A private definition that nothing
uses is a warning.** A private helper is often written before its first
caller, and an error would fail the check while that caller is unwritten.

**There is no level between `internal` and `public`.** Swift's `package`
level works because the code it spans is versioned as one unit. Truss
versions each package separately, so two packages that shared more than
their public definitions could be paired at versions that were never checked
together. Code that shares its internals belongs in one package. That costs
nothing, because a package is not a unit of building.

## The standard library

Truss is batteries included, so most programs need no other dependency. Every
dependency is a target for a supply-chain attack.

The standard library is part of the toolchain. A package names the language
version that it is written for, as in `truss = "1.4"`. Packages written for
different versions build together, as Rust's editions allow.

### Maps and sets

`Map` and `Set` iterate in insertion order until an entry is removed: a
removal moves the last entry into the removed entry's place, so it costs O(1)
instead of the O(n) of shifting every later entry. The order never varies from
run to run, so tests stay deterministic and their results can be cached.

**A `Map` resists hash flooding deterministically.** The usual defense is a
random hash key for each process. That would change timing and allocation
counts from run to run, and make a test near its time limit flaky. Instead, a
key whose 16 probed slots are all full goes into one balanced tree for the
whole map, ordered by key, so the worst case is O(log n), which a `cost`
clause can promise. This is why a key is `Ordered` as well as `Hash`.

| Rule | Reason |
|---|---|
| A `Map` keeps its keys and its values in two lists. | A value lent `mut`, as by `get_or_insert`, leaves the list of keys unchanged, so the invariant of the index over the keys holds with no new proof. A lookup's comparisons read only the keys. |
| `retain` on `Map` and on `SortedMap` takes the key and the value as two parameters. | A `Map` holds no `Entry` to lend, and building one would move or copy both. One shape of callback serves both maps. |

### Conventions

| Convention | Reason |
|---|---|
| Methods are declared once on `List` or `String` with read-only `self` when ownership is unnecessary. | Views inherit read-only methods, `Array` inherits `List` methods ([Method lookup](#method-lookup)), and `modifies self[..]` lets in-place methods accept ranges. |
| Methods shared by all integer types or both float types live in a sealed trait. | Generic code can call them under a bound, and one contract applies to every conforming type. |
| `FloatingPoint` is sealed to `Float32` and `Float64`. | Generic code over `FloatingPoint` can rely on IEEE 754 semantics for `Bits`, `is_nan`, and `ieee_` comparisons. |
| A capability declares only primitive operations. | A narrowing implementation or a fake has few methods to write. |
| A callback that receives an element of the receiver states so in its function type's `requires`. | A lambda knows a fact about its argument only where the callee states it, so a caller's fact about every element reaches the lambda only through that `requires`. |
| Every failure of the operating system is a `SystemError`. | Code that reads a file and sends it over a connection handles one error type. |
| Text in an embedded language is a tagged template, and a `processes.Command` is a program and a list of arguments. | Neither is a string that is passed to an interpreter, so neither allows an injection. |

## Packages

Rules: [PACKAGES.md](PACKAGES.md).

A package is the unit of every boundary that Truss checks: paths, `internal`
and `opaque`, the homes of methods and `impl`s, grants, and versions.

| Rule | Reason |
|---|---|
| A package is not a unit of building. | Results are cached per definition, so splitting a package makes no build faster. A package is split only where a boundary should be checked. |
| A project lists no members. | A list is one more file that every agent that adds a package must edit, and so one more place for a merge conflict (*parallel agents*). |
| A dependency names a package, never a path to it. | Moving a directory breaks no dependency. |
| A project's package replaces the registry's package of the same name. | This is how a dependency is patched before its owner releases a fix, with the patched copy in the repository for a reviewer to see. |
| A registry package is named `owner.name`. | Much malware arrives by typosquatting. LLMs make it worse by inventing package names, which attackers then publish. With an owner in the name, every path that uses the code says who published it. |

### Versions

Rules: [Choosing versions](PACKAGES.md#choosing-versions),
[Versions](PACKAGES.md#versions).

**A build holds one version of each package,** because a path means one
thing. Where two versions share a build, one path names two types, which is
Rust's "expected `Vector`, found `Vector`".

**A build uses the newest version that any of its packages was checked with,
and nothing newer.** This is Go's minimal version selection. Selecting the
newest release that a range allows puts a release that was published an hour
ago into every build, which is how a compromised release reaches thousands
of machines before anyone has read it.

| Rule | Reason |
|---|---|
| There are no version ranges and no solver. | Selecting versions under ranges is NP-complete, and its answer changes as packages are published. The answer of minimal version selection depends only on the lock file, so it is the same on every machine, every day. |
| Two edits to a lock file merge by taking the higher version of each package. | A solver's lock file cannot be merged without solving again (*parallel agents*). |
| A release may change a function's result within its contract. | This is how a fix reaches its users. A guarantee that users are meant to rely on goes in an `ensures`. |

### The registry

Rules: [The registry](PACKAGES.md#the-registry).

| Rule | Reason |
|---|---|
| A package is published as its source. | The code that a reviewer reads in the registry is the code that compiles. |
| The registry keeps an append-only public log of the hash of every version, as Go's checksum database does. | The registry cannot give two users different code under one version. |
| The registry signs proofs and test results computed for each release. | Fresh environments avoid re-proving the entire dependency graph, and any user can recompute and catch a forged signature. |

## Target CPUs

**An x86-64 program is built for the x86-64-v3 level:** AVX2, FMA, BMI1,
BMI2, LZCNT, MOVBE, F16C, and the features of the levels below. A project's
manifest can name another level, from `"v1"`, the baseline, to `"v4"`. An
ARM64 program targets ARMv8.0 on Linux and Apple silicon on macOS.

| Option | Consequence |
|---|---|
| x86-64 baseline (Go, Rust) | `fused_multiply_add`, rounding operations, and `count_ones` lack single instructions, slowing the standard library's portable float functions ([Floats](#floats)). |
| x86-64-v2 | Rounding and `count_ones` become single instructions, but `fused_multiply_add` and branchless `leading_zeros` are still unavailable. |
| x86-64-v3 | All of those operations are single instructions, with 256-bit vector registers. Excludes pre-Haswell Intel (2013), pre-Excavator AMD (2015), pre-Gracemont Atom (2021), and VMs without AVX. |
| Host CPU | Builds cease to be reproducible, and cached artifacts can emit instructions unsupported on other machines. |

| Rule | Reason |
|---|---|
| The target level changes no result. | Float operations fuse only at explicit `fused_multiply_add` calls and are never reordered, so cached test results hold across levels (*determinism*). |
| A development build uses the release target level. | Tests execute the same hardware instructions as release builds. |
| Startup checks required CPU features before `main`, exiting with status 126 and naming the missing feature. | Prevents opaque illegal-instruction crashes, matching Go's target-level check. |
| The startup error names the highest level supported by the machine. | An agent can fix the manifest in one line without inspecting CPU flags. |
| The level is set in the project manifest, not an environment variable or dependency. | A program has one target level, recorded reproducibly in the project. |
| A manifest names a level, never a CPU or individual feature. | The four levels form a closed, stable set that startup checks cover completely. |
| ARM64 targets ARMv8.0 on Linux and Apple silicon on macOS. | Raising Linux to ARMv8.1 adds atomics at the cost of excluding Cortex-A72 hardware such as the Raspberry Pi 4. |

## Omitted features

| Feature | Reason |
|---|---|
| Comments | [Comments](#comments) |
| Numeric literal suffixes | [Number literals](#number-literals) |
| Tuples without a name, such as `(Int64, String)` | Naming by position lets users mix up which is which. A [tuple type](#tuple-types) has a name and named fields, and matches by position only in a tuple pattern. |
| Type aliases | A type name always means one type. |
| A garbage collector, lifetimes, stored references, and mutable global state | [Values and ownership](#values-and-ownership) |
| Destructors | [Handles](#handles) |
| Generators and coroutines | [Lending methods](#lending-methods) and [Loops](#loops) |
| Closures that mutate captured variables, trailing lambdas, short lambda forms, and implicit lambda parameters | [Lambdas](#lambdas) |
| Overloading by parameter type | [Overloads by receiver mode](#overloads-by-receiver-mode) |
| `into()` | Rust infers the target of `into()` from context, which is a common source of inference failures. A conversion names its target, as in `Int64.from_integer(count)`. |
| `++`, `--`, and chained comparisons | [Operators](#operators) |
| A string concatenation operator | [Strings](#strings) |
| Exceptions and catching a panic | [Failure](#failure) |
| `exit` | [Capabilities](#capabilities) |
| `async` | [Concurrency](#concurrency) |
| A mutex as a value | [Shared state](#shared-state) |
| Blanket `impl`s, overlapping `impl`s, and specialization | [Traits and laws](#traits-and-laws) and [Implementations](#implementations) |
| A type that hides a value's type behind a trait, such as Rust's `dyn Trait`, and downcasting | [Dispatch](#dispatch) |
| Macros | `derives` covers the uses of Rust's `#[derive]`, and a procedural macro would run a dependency's code during a build ([Grants](#grants)). |
| Expected-time bounds | [Cost clauses](#cost-clauses) |
| `assume` | [Proofs](#proofs) |
| Import aliases and relative module paths | [Modules and visibility](#modules-and-visibility) |
| A visibility level between `internal` and `public` | [Visibility](#visibility) |
| Foreign code and conditional compilation | Foreign code bypasses Truss's memory, capability, and proof guarantees. |
| Version ranges, a version solver, and 0.x versions | [Versions](#versions) |
| Optional features of a package, such as Cargo's features | Unreachable code is never compiled or granted capabilities, so feature flags save nothing while creating untested combinations. |
| A separate list of dependencies for tests | The dependencies that only tests reach are computed when a package is published. |
| A dependency on a git repository or a directory | Unpublished code is worked on in the project that uses it. |
| Build scripts, install scripts, and code generators | [Grants](#grants) |
