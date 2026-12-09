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
- [Values and ownership](#values-and-ownership): [Parameter modes](#parameter-modes), [Copying](#copying), [Views](#views), [Mutable borrows](#mutable-borrows), [Loops](#loops), [Cursors](#cursors), [Lambdas](#lambdas), [Handles](#handles)
- [Constants](#constants)
- [Functions](#functions): [Calls and arguments](#calls-and-arguments), [Explicit type arguments](#explicit-type-arguments), [Conditions](#conditions), [Termination](#termination), [Cost clauses](#cost-clauses), [Function types](#function-types), [Callback contracts](#callback-contracts)
- [Methods](#methods): [No overloading](#no-overloading)
- [Statements and blocks](#statements-and-blocks): [Patterns](#patterns), [`match`](#match), [`is` and `let ... else`](#is-and-let--else), [Errors](#errors), [Ranges and collection literals](#ranges-and-collection-literals)
- [Expressions](#expressions): [Operators](#operators), [Integers](#integers), [Floats](#floats)
- [Failure](#failure)
- [Capabilities](#capabilities): [Standard capabilities](#standard-capabilities), [`main`](#main), [Grants](#grants)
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
semantics. A call can then mutate only its `mut` arguments and state owned
by the capabilities it `uses`, concurrent code has no data races, and a value
is freed when its owner's scope ends. The cost is that references cannot be
stored in collections or `var` bindings. Views, mutable borrows, and cursors fill the roles of stored
references. See [Values and ownership](#values-and-ownership).

**Effects are capabilities.** Any impure function must list the capabilities
it `uses`, and callers supply their implementations. Tests supply fakes, so
test results are deterministic and cached until the code they run changes.
See [Capabilities](#capabilities).

These recurring principles are cited by name in later sections:

| Principle | Statement |
|---|---|
| O(change) | Building, testing, and proving an edit cost work proportional to the edit, not the project. |
| Determinism | Tests and proofs give the same result on every run and machine, enabling caching and eliminating flakiness. |
| Local reasoning | Types, ownership, and proofs are decided from one definition and the signatures it names. |
| Nothing hidden | Allocations, mutations, effects, failures, and control transfers are explicit at the site where they occur. |
| One spelling | Each construct has one canonical syntax, avoiding style diffs before formatting. |
| LLM habits | Habits carried over from other languages that Truss would interpret differently are errors, never silently different semantics. |
| Parallel agents | Routine edits touch few files, and independent correct edits merge into a correct program. |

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
| A literal takes its type from its context, and has no suffix. | *One spelling:* `3` is written the same way for every integer type. Locals initialized from literals take their type from their first use ([Functions](#functions)). |
| A literal operand takes the type of the other operand. | Typing never consults `impl`s, so adding an `impl` never makes an existing literal ambiguous, as Go's untyped constants do. |
| A leading zero is an error. | `0755` is octal in C and the shell, where it sets file permissions. Reading it as decimal would silently set the wrong permissions (*LLM habits*). |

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
| A type keeps its fields in declared order. | Diagnostics, derived `Ordered`, and derived `Serialize` all read one canonical field order. |
| Record memory layout is unspecified. | Reordering fields reduces padding without breaking programs, as in Rust and Zig. C interop would need an explicit layout declaration such as Rust's `repr(C)`. |

### Tuple types

Rules: [Tuple types](SPECIFICATION.md#tuple-types).

Iterating over a map, an `enumerate`, or a `zip` yields records whose field
names stand for positions: `key` and `value`, `index` and `element`, `first`
and `second`. Matching them by name forces either those placeholder names or
verbose labels such as `(key: word, value: count)`. A tuple type declares
that its field order is part of its API, letting a tuple pattern bind fields
by position to meaningful names: `for word, count in counts`.

| Rule | Reason |
|---|---|
| A record matches by position only if declared a tuple type. | Reordering two fields of an ordinary record would otherwise silently swap positional bindings. |
| A tuple pattern has no parentheses. | Parentheses always match fields by name, so pattern syntax never depends on whether the scrutinee is a tuple type. `for (_, group) in groups` is rejected (*LLM habits*). |
| A tuple pattern must be the entire pattern of a `let`, `var`, or `for`. | Without parentheses it cannot nest, and in `match` arms or lambda parameters commas already separate distinct values. |
| A tuple type is constructed positionally, then by label. | Field order is part of its API and construction names the type explicitly. Patterns infer their type from the scrutinee, so parenthesized patterns still match by name. |
| In a tuple pattern or positional tuple construction, a bare name matching a different field is an error. | Catches swapped arguments or bindings such as `for value, key in ports` or `Span(end, start)`. |
| Anonymous tuples `(T1, T2)` have no field access (`value.0` is an error) and are accessed only by destructuring. | Returning multiple unrelated values without anonymous tuples forces wrapper structs that spread through callers as god objects. Disallowing `.0` forces callers to destructure immediately into named bindings. |

### Recursive types

Rules: [Recursive types](SPECIFICATION.md#recursive-types).

A recursive variant must be marked `indirect`, making heap allocation
explicit at the type declaration (*nothing hidden*).

### Generic parameters

Rules: [Generic parameters](SPECIFICATION.md#generic-parameters).

Generic code is monomorphized, giving zero runtime overhead at the cost of
forbidding polymorphic recursion.

**Value parameters are always `UInt64`.** Types depend on values only for
sizes and counts such as the length of `Array[UInt8, 32]`, which bodies
compare against `UInt64` lengths. Discrete modes use marker types instead,
and type arguments do not support arithmetic (so signed parameters are
unneeded). The type `count: UInt64` is still written explicitly so readers
know its type in the body.

### Invariants

Rules: [Invariants](SPECIFICATION.md#invariants).

**An invariant must hold whenever external code can observe the value, and
may be broken temporarily inside an update.** For example,
`SortedList.insert` appends an element and then shifts it into place. No
other code can observe the unsorted intermediate state: the list has no
aliases, panics terminate the program, and capability calls always return.

**An invariant cannot call a function whose proof depends on its type.**
Function contracts are proven under the assumption that arguments satisfy
their invariants. Calling a function that takes or constructs the type
inside its own invariant would therefore create a circular proof.

**An invariant cannot call methods on recursive sub-values of the same
type** (such as `rest[0].head()`). Allowing this soundly would require
verifying that every path back to the invariant passes only strictly smaller
values, since a callee that wraps its argument in a larger value would still
close an unsound cycle. Constraints on recursive sub-values are written with
patterns over their fields instead.

| Rule | Reason |
|---|---|
| An invariant belongs to the whole type, never to one variant. | It can state facts across all variants, and a clause after the last variant is unambiguous. Per-variant conditions use `match` or a constrained field type. |
| An invariant clause calling a module-private definition is opaque outside its module. | Other modules cannot see the private definition and cannot construct a value that breaks the clause without proving it. |
| A type with an invariant can still expose its fields. | An invariant constrains values; `opaque` controls construction and hides representation ([Visibility](#visibility)). |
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
| A call mutates only its `mut` arguments and state owned by the capabilities it `uses`. | A callee mutates a value through an alias not named in its signature. |
| A method may break its type's invariant partway through an update ([Invariants](#invariants)). | An alias observes the half-updated value. |
| Branches of a `concurrent` block have no data races ([Concurrency](#concurrency)). | Two branches mutate the same value through different names. |
| Amortized cost bounds compose ([Cost clauses](#cost-clauses)). | Two aliases to the same structure each spend its potential. |

Rust also forbids aliased mutation. It keeps references that can be stored,
and pays with lifetime parameters in signatures and types. Truss gives up
stored references instead, as Hylo does. No signature carries a lifetime,
and the ownership check reads one function at a time: its body and the
signatures it calls (*local reasoning*).

| Use of a reference | Replacement |
|---|---|
| Pass an argument by reference | [Parameter modes](#parameter-modes) and [views](#views) |
| Return a read-only reference to a part of a value | A returned [view](#views) |
| Return a mutable reference to a part of a value | [Mutable borrows](#mutable-borrows) |
| Iterate with an iterator that borrows its collection | [Loops](#loops) by position, and [cursors](#cursors) |
| Capture a variable in a closure | Capture by view, or lent `mut` for one call through the lambda's `modifies` ([Lambdas](#lambdas)) |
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

**A returned view is assumed to view every read-only and view argument, and
every argument passed `mut`, unless the signature narrows it with `views`.**
A signature therefore carries no lifetime parameters. The default rule
over-approximates and excludes `Plain` arguments such as indexes, so
single-argument getters need no annotation. When a function takes extra
parameters that the result does not view (such as `Map.get(self, key)` or
`Regex.split(self, text)`), returns a view of a constant (`views nothing`), or
returns only views already held inside a parameter (`views in self`, as on
`core.Cursor.next` and `List.pop`), a `views` clause names the viewed sources
just as `modifies` names the changed parts. A `mut` argument is included in
the default so that a method such as `Peekable.peek(mut self)`, which advances
its cursor before returning a view of the buffered element, needs no extra
annotation.

**A view is a mode of a type, written `view T`, not a separate type.** A
second type would duplicate every method and force copies across APIs. With
one type, ownership is stated only where it matters: fields, type
arguments, return types, and stored parameters. Every type has a view, so a
method hands out read access to any part by returning `view T`, and a record
holds a borrowed part in a field of type `view T`.

**A view never costs a copy proportional to the value.** A view of most
types is a pointer, or the value itself when the value is at most 16 bytes
and holds no `Array`, which is how a read-only parameter is passed. Copying
a record to make its view would make an innocent-looking `-> view T` cost as
much as `-> T`.

**A view of a `Plain` type without an `Array` is the type itself.** Such a
view would be a copy anyway, and a name bound to such a value is already a
copy, so `view Int64` and `Int64` are one type and no API needs to choose.

**`ViewByValue` lets a library type say how its view is laid out.** A view
of a `List` must be a `List`, not a pointer to one: a `List[view String]`
must pass where a read-only `List[String]` is expected, and a range of a list
is a `view List` that no place holds. A type declares `ViewByValue` to opt
in, and the compiler checks the declaration, so `List` and `String` follow
the same rule as a user's `Rope`. A *header*, such as `List` or `Map`, holds
only pointers and `Plain` data, so its view is a copy of its bytes. A
*wrapper*, such as `Option`, holds its type parameters, so its view is the
wrapper of views, and `Option[view String]` is what `get` returns. The trait
is never derived from the fields alone, because a view of every record of
`String` fields would then copy all its fields.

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
`Hash`, so views work as `Map` keys, and `Ordered` (inheriting `max`, `min`,
and `clamp`), so views work in `sort`.

| Rule | Reason |
|---|---|
| Whether a type is a view is inferred from its fields and type arguments. | A view cannot escape inside a record or collection, and only the viewed part needs annotation. |
| Generic code that stores a value requires `Storable`. | A type parameter may stand for a view; the bound prevents generic code from letting a view escape. |
| Mutable borrows are never stored in `var`, collections, or `mut` parameters. | Local `let` bindings and finite wrappers (`Option[mut T]`, `(mut A, mut B)`) track exclusive provenance by liveness without lifetime annotations. |
| A range passes `mut` only to a parameter declared `modifies items[..]`. | A range has no capacity of its own, so `push` would overwrite adjacent elements. `modifies items[..]` guarantees unchanged length so one function serves both lists and ranges. |
| Read-only arguments ignore `view` when matching parameter types: at the top level for every type, and inside a type argument only for a header. | A view of a header shares the header's layout and read-only parameters cannot mutate, drop, or store it, letting `view String` look up `Map[String, Int64]` without allocating. A view of another type inside a type argument is a pointer, so `List[view Declaration]` is laid out unlike `List[Declaration]`. |
| A place of a header type at an undecided type parameter infers a view (e.g., `Some(names[0])`). | Moving the place is illegal; inferring a zero-cost tracked view avoids requiring `copy()` unless ownership is declared. A place of another type is not inferred as a view, because its view inside a type argument is a pointer, so an inferred `Option[view Cell]` would not pass where a read-only `Option[Cell]` is expected. |
| A parameter declared `T` is borrowed for the call; `view T` may be stored in a `mut` parameter. | Most functions only read arguments, so `T` promises nothing stays borrowed while `view T` alerts the caller's ownership check. |

### Mutable borrows

Rules: [Mutable borrows](SPECIFICATION.md#mutable-borrows),
[Indexing](SPECIFICATION.md#indexing).

A function or method returns exclusive mutable access to a part of its `mut`
parameters using the type `mut T` (or a finite wrapper such as `Option[mut T]`
or `(mut A, mut B)`) with ordinary `->` return syntax. Mutating an element of a
type other than a `List` or an `Array` calls `core.IndexMut.at_mut`, which
returns `mut Self.Output`, so user collections get the same indexing syntax as
`List`.

**No lifetime annotations are required.** Because mutable borrows cannot be
stored in `var`, collections, `Shared`, `indirect` variants, or parameters, a
returned mutable borrow always originates from the callee's `mut` parameters.
The caller's ownership check tracks exclusive provenance by liveness (non-lexical
lifetimes) and locks every `mut` argument of the call (narrowed by `modifies`)
until the returned borrow's last use.

**No code of the callee runs after return.** Swift's `_read` and `_modify`
accessors suspend as coroutines and resume after the caller's access ends.
Truss avoids coroutines because a reader would have to follow code running after
the call, and both ownership checking and proof obligations would need rules for
early exits while suspended. Types that must update derived state on assignment
take the new value directly, as `IndexAssign.assign` does for `bits[i] = true`.

**Prophecy encoding in proofs.** The prover encodes `mut T` as a pair
`(current: T, final: T)`. Creating a mutable borrow allocates a fresh prophecy
for `final` and writes it to the borrowed place immediately; ending the borrow
checks type invariants on `current` and assumes `final == current`. This
handles local `let` borrows, reborrows, `Option[mut T]`, tuples, branches, and
loops in one unified model.

| Rule | Reason |
|---|---|
| Reading an element and mutating it in place are separate traits, `Index` and `IndexMut`. | A packed collection such as `BitSet` has no place to borrow `mut`; it implements `Index` and `IndexAssign`. |
| A function returning `mut T` borrows only from its `mut` parameters, never from locals or temporaries. | The callee's stack frame need not outlive the call, so it compiles to an ordinary function returning a pointer (`T *`, with null-pointer niche optimization for `Option[mut T]`). |
| A call returning `Holds_mut` exclusively locks all of its `mut` arguments (or their `modifies` parts) until the borrow's last use. | Without lifetime annotations, the caller conservatively assumes the borrow may point into any `mut` argument. |
| An element or range of a `List` or `Array` is a place, not an `IndexMut` call. | Treating elements as places lets disjoint elements such as `mut items[0]` and `items[1]` be borrowed simultaneously when proven distinct. |

### Loops

Rules: [Loops](SPECIFICATION.md#loops).

A `for` loop over a collection visits it by position: the loop evaluates
`count()` once, and each iteration binds the view `element(position)`
returns. The
alternative is a generator: a method that is suspended between
iterations. A generator keeps its locals alive across the loop's body, and
it needs rules for the code that runs when the loop exits early. That is
the coroutine that mutable borrows avoid.

In a loop by position, the collection's code runs only inside `count` and
`element`. A loop over a `List` or an `Array` calls no
`element`: each iteration binds the element place `items[position]`. The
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
| Viewing elements and borrowing them `mut` are separate traits, `Iterable` and `IterableMut`. | A packed collection such as `BitSet` has no place to borrow `mut`. |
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
| `Zip` is a `FiniteCursor` when its first cursor is. | A type has only one `impl` of each trait, so `Zip` cannot also implement it when only its second cursor is finite. |
| `Chain` and `Peekable` are not `FiniteCursor`s. | Adding two `UInt64` counts can overflow, and a saturating sum need not decrease. |
| `Enumerate` ends when its next index would be `UInt64.maximum`. | Every index it gives then has a successor, so `index + 1` proves over any source. A `FiniteCursor` source runs out first. Over a source that may never end, a saturated index would repeat, and a checked increment would make every loop over the cursor use `Panic`. A type invariant takes no `when` condition, so the prover cannot carry `index + source.remaining() <= UInt64.maximum` from one `next` to the next to show that a `FiniteCursor` source never reaches the end. |

### Lambdas

Rules: [Lambdas](SPECIFICATION.md#lambdas),
[Function types](SPECIFICATION.md#function-types).

A lambda captures local variables by view. It mutates a captured variable
only if its `modifies` clause lists the variable, as in
`fn(item) modifies total { total += item }`, and such a lambda is passed only
to a parameter whose function type says `modifies captures`. Every other
lambda reads its captures only, so a callee may call it from `concurrent`
branches and a proof may treat it as a function of its inputs. One function
type covers what Rust splits into `Fn` and `FnMut`: the `modifies captures`
clause marks the second, and an `own` parameter marks a function that can be
stored.

A lambda has no `requires` or `ensures` clauses of its own. Its
preconditions come from the callee's parameter type: for example,
`make: (fn(index: UInt64) -> Element requires index < count)` lets the
lambda assume `index < count`. Its postconditions come from its body, which
the callee's contract can reference as `make.ensures(index, element)`
([Callback contracts](#callback-contracts)).

| Rule | Reason |
|---|---|
| Only a lambda that captures nothing can be stored; function parameters are non-escaping unless `own`. | A capturing lambda is a view, and a view cannot escape. |
| A lambda views each variable it captures, even a variable that is itself a view, and cannot outlive the variable's scope. | A lambda's environment holds the address of each captured variable, so evaluating a lambda copies nothing and allocates nothing. One environment per lambda in each call of the enclosing function then serves every evaluation: the closures alive at once all see the same scopes of their variables. |
| A lambda lists in `modifies` the captured variables that it mutates. | *Local reasoning.* The call names every variable that it may change, as `mut x` does for an argument. Without the clause, a callback that threads state takes it as a `mut` parameter, and every helper that passes the callback on repeats that parameter and its type. |
| Only a parameter whose type says `modifies captures` accepts a lambda with `modifies`. | The clause is the callee's promise to call the function sequentially. A callee may call a parameter without it from `concurrent` branches, which would race on the lambda's variables. |
| A callee never calls two `modifies captures` functions at once, and one call may pass several lambdas that modify the same variables. | A visitor with several callbacks, such as one for entering a node and one for leaving it, keeps one state. The cost falls on the rarer callee that would run two callbacks concurrently. A lambda that only reads a variable another one modifies stays rejected, since a proof of it assumes that its captures do not change. |
| `modifies captures` is a clause of the function type, not a `mut` mode on the parameter. | The callee never mutates the function value, and `mut visit` would read as if it did. The clause names the modified variables: the argument's captures. |
| A lambda with `modifies` is written as an argument and lends its variables for that call alone. | `mut` access is never stored. Each listed variable is a `mut` argument of the call that the callee does not see, so the checks of `mut` arguments cover it: aliasing among arguments, invariants at the call, races between branches, and the facts a proof keeps across the call. No lifetimes are needed. |
| A lambda cannot list a variable whose type holds a view or a function. | The lambda could store in the variable a view of a value that ends first. Rejecting the listing is simpler than tracking what each call of the lambda stores. |
| A function that may modify its captures is called and passed only by its name, and no type argument holds it. | Every call is then a use of one place, so the race check sees two branches that call it. An alias would hide the second call, and generic code cannot tell that a value of a type parameter may modify its captures. |
| The prover forgets the value of each variable that a lambda modifies, across the call and at each call of the lambda. | Each call may see values that earlier calls left. A `for` loop with an `invariant` is the tool when a proof needs the accumulated value. |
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

## Functions

Rules: [Functions](SPECIFICATION.md#functions).

**Type inference stops at the statement.** Signatures are written in full,
and each `let` or `var` decides its own variable's type. Unlike Rust, OCaml,
and Haskell, a variable's type never depends on uses later in the body, so
types stay readable on their declaration line and type checking stays fast
(*local reasoning*). The cost is an explicit annotation when the initializer
alone is ambiguous, as in `var names: List[String] = []`.

A local initialized purely from numeric literals is the one exception: it
takes its type from its first use. Otherwise `let limit = 10` would default
to `Int64`, forcing annotations throughout `UInt8` and `UInt64` code.

### Calls and arguments

Rules: [Calls and arguments](SPECIFICATION.md#calls-and-arguments).

Function parameters are ordered, so calls accept positional arguments.
Record fields are unordered, so record construction requires labels (except
for [tuple types](#tuple-types)).

| Rule | Reason |
|---|---|
| Arguments are positional, with optional labels. | Most languages pass arguments positionally (*LLM habits*), and optional labels let callers name arguments where clarity matters. |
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

**Generic clauses can be conditional on trait bounds.** Whether
`List.collect` terminates depends on its cursor, so it declares
`uses RunForever unless Source: core.FiniteCursor`. Without conditional clauses,
every generic function and its callers would need separate terminating and
potentially diverging versions (the function coloring problem). While
`uses Source.Uses` forwards capabilities from a type parameter's methods,
`when` and `unless` let a function condition its own capabilities,
contracts, and costs on the caller's type arguments.

**Any capability may carry a condition on values (`uses X unless P`).** This
replaces `requires P` with a choice at each call site: prove `P`, or hold
capability `X`. For example, `Option.expect` declares
`uses Panic unless self is Some(_)`, so callers that prove a value is `Some`
need not declare `Panic`. Each capability's absence imposes its own proof
obligation when `P` holds: without `Panic`, potentially failing operations
must be proven; without `RunForever`, loops and recursion must terminate;
without any other capability, calls using it must be unreachable.

| Rule | Reason |
|---|---|
| A condition is a conjunction of trait bounds or of value expressions over arguments. | Type checking resolves bounds via `impl` lookup; the prover resolves value conditions. |
| A function whose `RunForever` has a value condition states no `time` clause. | `when` accepts only bounds, so no `time` clause can state when the function terminates. |
| A grant covers a value-conditioned capability as it covers the capability itself. | A dependency may call the function when the condition fails, so its manifest must grant the capability. |
| A body with `uses X unless P` is proven both with `X` and under `P` without `X`. | When `P` holds, the function promises not to use `X`, ruling out calls or panicking operations that require it. |
| Specifications may call functions with value-conditioned capabilities by proving their conditions. | When the conditions hold the call is pure, keeping functions such as `text.byte(i)` usable in invariants and contracts. |
| Trait methods take value conditions; an `impl`'s condition must be implied by its trait's. | Generic operators and conversions guard overflows like built-in types, and proving the trait's condition satisfies every `impl`. |
| A capability method takes no value condition. | `provide` chooses the implementation at run time, so a caller's proof cannot constrain the provider's effects. |
| `when` takes no value condition. | `requires P ==> Q` and `ensures P ==> Q` already express conditional contracts. |
| Every function and loop clause takes a `when` condition. | Conditional contracts require conditional loop invariants and measures that call methods from the condition's bounds, such as `source.remaining()`. |
| Associated capability sets take conditions, as `uses` does. | A cursor adapter whose `next` loops over its source can drop `RunForever` when `Source: core.FiniteCursor`. |
| A conditional clause is checked with its bounds; the body is checked without them. | The body runs for every instantiation, while the clause describes only instantiations meeting its bounds. |
| Conditions follow `when` or `unless`. | `if` starts a statement on a new line, and `where` stays an error because Rust uses it for caller bounds (*LLM habits*). |

### Termination

Rules: [Termination](SPECIFICATION.md#termination), [Loops](SPECIFICATION.md#loops),
[Recursive types](SPECIFICATION.md#recursive-types).

**Non-termination is a capability.** A function may diverge only if it
declares `uses RunForever`, just as Koka tracks divergence with the `div`
effect. Representing divergence as a capability avoids special rules:
function types without `RunForever` accept only terminating functions,
specifications (which allow no capabilities) automatically require
termination, and generic code can combine `RunForever` with capability
parameters like any other effect.

**Termination analysis tracks indirect recursion through higher-order
values.** A function can reach itself not only via direct calls, but also by
passing a function value, satisfying a trait bound with an `impl`, or
providing a capability `impl` that a callee invokes. Ignoring indirect edges
would let a trait method and a generic helper call each other without a
termination check. Because Truss has no mutable globals and enforces the
positivity rule below, every indirect cycle is visible within a single
package.

**A type cannot hold a terminating function that takes the type.** With
`type Knot(run: fn(Knot) -> Bool)`, calling `knot.run(knot)` can recurse
infinitely with no visible cycle in the call graph. Coq and Lean forbid such
negative occurrences for all function types (strict positivity); Truss
forbids them only without `RunForever`, so
`type Button(on_click: (fn(Button) uses RunForever))` is legal.

**An associated capability set propagates divergence through traits.**
`Cursor.next` declares `uses Self.Uses`. A socket cursor puts `RunForever`
in its `Uses` while a list cursor does not, so `skip` terminates on a list
and requires `RunForever` on a socket.

**Structural recursion uses size-change termination.** Every cycle of calls
must pass some parameter a strictly smaller part of itself, without needing
a fixed parameter order, as in Agda and Isabelle. To supply an induction
hypothesis for proofs without an explicit `decreases`, the prover constructs
a lexicographic ranking from the size-change graphs (following Krauss and
Ben-Amram–Codish's SCNP) so mutual contracts cannot prove one another
circularly.

**Higher-order structural recursion relies on parametricity.** A generic
function is checked once for all type arguments and cannot fabricate values
of an unconstrained type parameter, so callbacks and trait methods receive
only parts of the arguments it was given. This reasoning stops whenever a
bound, callback, or type can produce fresh values of the type parameter, and
it relies on Truss having no specialization, downcasting, or runtime type
tests.

| Rule | Reason |
|---|---|
| Structural recursion needs no annotation; other recursion states `decreases`. | An explicit clause for non-structural recursion is more predictable than inferring arbitrary measures, as in Lean. |
| A function named as a value is compared as the lambda that calls it. | Both pass the same code, so the prover accepts both or neither. The `requires` of the parameter's function type holds at every invocation, so the comparison stays modular. |
| `decreases` is not tracked through an `impl` passed for a bound. | Parametricity tracks sub-values, and a bound states no `requires` that relates its methods' inputs to the caller's measure. |
| Recursion through a derived or inherited trait method is rejected. | Neither declares a measure for the `impl`, and re-proving a trait's provided body per `impl` breaks modular verification. Writing the method in the `impl` supplies the measure. |
| Comparison-bounded `while` loops and `FiniteCursor` `for` loops have default measures. | Loops counting toward a bound (including `&&`-guarded bounds checks) default to the distance between bounds, as in Dafny, and `FiniteCursor` supplies `remaining()` once for every loop. |
| Explicit `decreases` measures are always checked, even with `RunForever`. | A written measure is a contract; declaring `RunForever` for one loop must not silently disable termination checks on other loops. |
| Default `while` measures and structural recursion are checked only without `RunForever`. | They are inferred from code that may intentionally loop indefinitely, such as rejection sampling. |
| Nothing implements `RunForever`. | Allowing `provide` for `RunForever` would let a function that does not declare it diverge. |
| A function using `RunForever` has no `time` clause; under `RunForever unless C`, `time` requires a condition implying `C`. | A diverging function has no time bound; when `C` holds, it terminates and can be bounded. |
| A manifest grants `RunForever` to a dependency like any other capability. | A dependency granted no capabilities terminates and has no external effects. |
| A capability method that waits for external I/O terminates unless it declares `RunForever`. | Blocking I/O returns once the OS answers; treating waits as divergence would force `RunForever` onto nearly every I/O function. |

### Cost clauses

Rules: [Cost clauses](SPECIFICATION.md#cost-clauses).

A caller's cost is proven from the cost clauses of its callees, so an edit
to one function invalidates only the bounds of its dependents (*O(change)*).

**Amortized bounds are proven with potentials,** following Automatic
Amortized Resource Analysis (AARA). AARA is sound only without aliasing,
because two references to the same structure could each spend its potential.
Mutable value semantics guarantees uniqueness, so amortized bounds compose,
and a value's potential includes the potential of its fields and elements.

**Potential is prepaid credit owned by a value.** Tying potential to
ownership ensures credit is never duplicated: `own` transfers it, `mut`
lends it, and read-only access leaves it untouched. Views and `Plain` types
therefore hold no potential (an implicit copy would duplicate credit), and a
capability provider's potential is owned and accounted for inside its
`impl`.

**Amortized callers account for amortized callees using only their declared
bounds.** Because an amortized callee's bound already accounts for potential
changes in the values it touches, callers never inspect the internal
potential formulas of foreign types. An amortized caller pays only for
potential it introduces itself (new values, field writes, and non-amortized
callees). A non-amortized caller must pay for any potential an amortized
callee spends, which is zero for a freshly created empty collection.

**An expected bound averages over the seed.** A hash map is `O(1)` only on
average over its hash function, so a function that hashes states a plain
bound that holds for every seed and a `cost expected` bound on the average
over every seed that the runtime can draw. The average is proven from the
plain bound by linearity, with theorems that bound each average, as
[Maps and sets](#maps-and-sets) does for the number of keys that share a
home.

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

A function type puts its clauses after its result inside parentheses, as in
`(fn(Request) -> Response uses Database, Log cost time O(1))`. Because
function types carry full `uses` and `cost` clauses, the clauses appear in
definition order and parentheses delimit where the type ends.

Cost bounds inside function types must be integer literals. Type checking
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

### No overloading

Rules: [Methods](SPECIFICATION.md#methods),
[Method lookup](SPECIFICATION.md#method-lookup).

**Truss has no overloading, neither by parameter type nor by receiver mode.**
Overloading by parameter type would cost three things:

1. Type checking would stop being local and fast. Swift's "expression too
   complex to type-check" errors come from overloads combined with literals
   that take their type from context, and Truss has such literals.
2. An overload added anywhere could change an existing call.
3. A reader could not tell which `process` runs in `process(item)`.

Overloading by receiver mode avoids parameter-type search, yet still makes
method names ambiguous wherever there is no receiver expression (function
values such as `String.to_bytes`, and cost terms such as
`time(String.to_bytes)`), lets a temporary receiver silently switch to a
different implementation and cost, and complicates method identity and
trait-conflict rules. Giving each operation its own name (`to_bytes` vs.
`into_bytes`, `at` vs. `at_mut`, `element` vs. `element_mut`) keeps every
callee unambiguous at call sites, in function values, and in cost clauses.

A trait with type parameters covers most uses of parameter-type overloading:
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
| Comparing a place with itself is an error outside specifications. | `x != x` tests for NaN in other languages but is always false in Truss, where every NaN equals every NaN (*LLM habits*). Any other self-comparison is redundant by `Equal` and `Ordered` laws. |

### Patterns

Rules: [Patterns](SPECIFICATION.md#patterns).

**A bare name in a pattern always binds; constants must be qualified** with
their module or type, as in Python. In Rust, adding a constant in one file
can silently turn a bare binding in another file into a constant check.

| Rule | Reason |
|---|---|
| A constant in a pattern must have structural equality. | Exhaustiveness and reachability compare constants by content; under float or custom `Equal`, distinct values such as `-0.0` and `0.0` would collide. |
| A variant is written under its type in an expression, and bare in a pattern. | Expressions make the type explicit when two types share a variant name; patterns resolve variants from the scrutinee's type. |
| A float literal is not a pattern. | `-0.0 == 0.0`, so a pattern `0.0` would silently match both. A guard states which is meant. |

### `match`

Rules: [`match`](SPECIFICATION.md#match).

| Rule | Reason |
|---|---|
| `match state, event` matches several values with no tuple. | Multiple scrutinees express state machines without constructing a tuple, while keeping scrutinees and positional patterns visually aligned. |
| Arms are separated by line breaks, as statements are. | *One spelling.* Rust makes the comma optional after a block arm. The cost is that a `match` does not fit on one line; `is` covers most one-line cases. |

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
| A type takes a literal by implementing `list.FromElements` or `map.FromEntries`. | User collections get the same literal syntax as standard collections, just as indexing, `for`, operators, and tagged templates use traits of the standard library. |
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
| `+=` exists, and `++` and `--` do not. | `a += b` evaluates the place `a` once, so a long place expression is not mistyped the second time, and an index is checked once. As expressions, `++` and `--` are confusing and rarely clearer than `+= 1`. |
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

**Conversions between built-in scalars are methods on the target type, not
`From` or `TryFrom` implementations.** `Int64.from_integer(count)` declares
`Panic unless` `count` fits, and `Int64.try_from_integer(count)` returns a
`Result`. Each is a single generic method on `FixedWidthInteger` with one
contract, avoiding a quadratic matrix of pairwise `impl`s. `From` and
`TryFrom` handle conversions involving library types, such as
`BigInteger.from(count)`.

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

**In functions with `uses Panic`, failing operations panic automatically.**
Because `uses Panic` already advertises that the function may crash, an
operation need not be rewritten as a checked call followed by `expect`, and
the panic already reports the failure and source location. Functions without
`Panic` must prove that every operation succeeds, so release builds omit
their checks.

| Rule | Reason |
|---|---|
| Code using `Panic unless C` proves its failing operations when `C` holds. | Declaring `Panic` for one `expect` then does not disable the proofs of instantiations that never panic. |
| A lambda with inferred capabilities takes `Panic` for a failing operation, or a call that uses `Panic unless`, if its enclosing code has `Panic`. | A lambda passed to `map` need not prove what its enclosing function does not, while a lambda matching a `Panic`-free function type still proves every operation. |
| The element that a loop visits is not a failing operation. | Its position is below the count that the loop read, and the loop holds its collection, so a loop in code with `Panic` checks nothing in a release build and does not use `Panic`. |
| `unreachable` is proven even when `Panic` is available. | `unreachable` asserts that the point cannot execute, so a crash there would contradict it. Deliberate crashes call `Panic.crash`. |

**A panic cannot be caught.** Catching a panic could expose a value whose
invariant was broken mid-update. Programs that must stay up prove panic
freedom instead: a server requires a `Panic`-free handler type so no request
can crash the process, while process-level failures are handled by a
supervisor.

## Capabilities

Rules: [Capabilities](SPECIFICATION.md#capabilities).

A function without `uses` is pure. Two goals rest on that rule:

- **Deterministic tests.** A test provides fakes of files, clocks, and
  networks, so its result is the same on every run and is cached
  ([Tests](#tests)).
- **A confined supply chain.** A dependency has only the effects that its
  signatures allow, which limits the damage that a compromised package can
  do ([Grants](#grants)).

**A capability method returns to its caller once, unless its return type is
`Never`.** Capability calls therefore compile as ordinary calls without
stack unwinding and never leave values half-updated. `Panic.crash` returns
`Never` and terminates the process, so no code observes abandoned state.
Recoverable early exits use `Result` and `?`, and there is no `exit`.

**Views cannot cross capability boundaries.** A caller does not know which
provider handles a capability call, so it cannot track whether a passed view
escapes, and a returned view into a provider's internal storage would dangle
after a subsequent call mutates it.

**Narrowing is ordinary code.** A capability `impl` can validate each call
and delegate to the outer provider without the caller knowing. Signatures
restrict *which* capabilities code holds; narrowing restricts *how* a
capability may be used.

| Rule | Reason |
|---|---|
| A callback uses capabilities only through a capability parameter. | One rule stays true: no `uses` means pure. A callback is pure by default, which is the safe default for code that runs in `concurrent` branches. |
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

**Grants cover transitive dependencies automatically.** Because a function's
`uses` clause must include every capability its callees use, a dependency
cannot grant its own dependencies more capabilities than it holds. If an
upgraded dependency adds a new capability to a function, every caller fails
to compile until its `uses` clause and manifest grant are updated.

## Concurrency

Rules: [Concurrency](SPECIFICATION.md#concurrency).

Concurrency is doing several things whose order is not fixed, such as
serving connections or waiting for a reply and a timer at once. Because
behavior can depend on event order, concurrency is an effect: spawning
concurrent branches uses the `Tasks` capability.

**A place that one branch mutates is used by no other branch.** The same
disjointness rule that forbids `swap(mut first, second: mut first)` prevents a
data race between branches.

**Truss has no `parallel` block, and `parallel` is reserved.** A pure
computation that uses several cores runs its parts as `concurrent` branches,
so its function declares `uses Tasks` and states no `cost time` clause.

**A task never outlives the block that started it.** This is structured
concurrency, as in Trio's nurseries. Branches can therefore read outer
places without lifetime annotations.

**Calls block, and there is no `async`.** Code waits by calling a capability
method that returns when ready. Because `uses` already separates code that
can wait from pure code, adding `async` would needlessly split functions
into two incompatible colors. Blocking calls also decouple code from the
runtime scheduler: because every wait lives inside standard-library
capability implementations, the runtime can map tasks to OS threads or
multiplex them across a thread pool without changing user code.

**Cancellation is an error value.** In a cancelled task, blocking calls
return a cancellation error value that `?` propagates along explicit return
paths. Unlike exceptions or dropped `async` futures, cancellation never
abandons a computation mid-execution. Timeouts and races need no dedicated
syntax: run two branches and let the first to return cancel the other.

### Shared state

Rules: [Shared state](SPECIFICATION.md#shared-state).

**Shared mutable state lives in a capability implementation,** because
mutable value semantics forbids sharing a mutable variable across tasks.
Declaring `uses Sessions` then explicitly marks every function that can
reach a shared session table.

**A `mut` capability implementation is a monitor.** Within one call, no
other task mutates the state; between calls, other tasks may. The prover
never models provider state across calls, so no proof assumes the state
stays unchanged between calls.

**Capability monitors cannot deadlock.** Because a capability `impl` can
call only capabilities provided in outer scopes, tasks always acquire
monitor locks strictly from innermost to outermost. To preserve this lock
order, a `mut` capability method cannot accept callbacks that use stateful
capabilities (`Panic` and `RunForever` are exempt because they have no
providers and acquire no locks).

**A mutex is not a value.** Locking a mutex mutates through a shared
reference, violating mutable value semantics, and independent mutex values
allow opposing lock orders that deadlock.

Data races are impossible, though a task can still wait forever for a
message that no task sends.

**Tests of concurrent code are deterministic.** A test's `Tasks` provider
runs one task at a time from a fixed seed, switching only at capability
calls. Because tasks share no mutable memory, call interleavings are the
only observable interleavings, turning concurrency bugs into reproducible
seeded failures instead of flaky tests. A test's fake clock advances
whenever all tasks are waiting, so timeout tests finish instantly.

## Strings

Rules: [Strings](SPECIFICATION.md#strings).

| Rule | Reason |
|---|---|
| Strings have no concatenation operator. | `+` stays numeric, and each allocation is written as an interpolation or a call (*nothing hidden*). |
| Adjacent literals do not join. | A missing comma in `["a" "b", "c"]` would silently merge two elements. |
| A `String` holds well-formed UTF-8. | Prevents overlong-encoding bypasses and slicing mid-character; every reader decodes the same characters. |
| The model of text is its bytes, and an offset counts bytes. | Byte-offset slicing is `O(1)` and matches stored bytes directly; character offsets require scanning. |
| Bytes become text only through validation, at run time or in a proof. | `from_utf8`, `from_utf8_lossy`, and `utf8_chunks` check bytes at run time; `from_valid_utf8` requires `utf8.is_valid` at compile time with zero runtime cost. |
| `from_utf8` stops at the first malformed byte; `utf8_chunks` yields every maximal subpart of an ill-formed sequence, each after the valid text before it. | Validation needs one counterexample and allocates nothing. A tool that reports or repairs bytes, such as a compiler or `from_utf8_lossy`, needs every malformed sequence and its offset. |
| A lossy conversion replaces each maximal subpart of an ill-formed sequence with one U+FFFD. | Matches Unicode and WHATWG decoding, so bytes (including OS file names) decode identically to browsers. |
| Reading a file as text fails with `InvalidData` when its bytes are not UTF-8. | A silent replacement hides corrupt or binary input from the program. A program that wants replacement reads the bytes and calls `from_utf8_lossy`. |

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
| Malformed literal text is a compile error. | A tag checks literal text via `is_valid_template` (required by `from_template`) using `assert ... by evaluation`, so construction cannot fail at run time. |
| A tagged template desugars to a constant, an `assert ... by evaluation`, and a `from_template` call. | It needs no separate ownership, verification, or runtime rules beyond those three constructs. |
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
`Index` can then say nothing about the element `at` returns, while the
`impl` for `List` says which element it is.

**An `impl` method keeps its trait's exact precondition.** It may restate
the precondition in the type's own terms, provided each implies the other.
Disallowing weaker preconditions ensures every trait postcondition, cost
clause, and restated clause holds for every call the method accepts. A
`proof fn` never runs, so it cannot panic: where its trait method uses
`Panic unless P`, `P` is part of its precondition. `Sequence.at` therefore
requires `0 <= key && key < self.length()` for `Index.at`'s
`Panic unless self.contains_key(key)`, and every index of a `Sequence` in a
specification is proven.

**A subtrait can strengthen the contract of a supertrait's method**
(specification inheritance). For example, `FiniteCursor` refines
`Cursor.next` to ensure that `remaining()` decreases, without `Cursor`
anticipating it. Any package can define such a subtrait and implement it for
types whose supertrait `impl` it owns; the underlying method body proves the
added clauses alongside its own contract under one consistent set of
assumptions.

| Rule | Reason |
|---|---|
| A restating subtrait can be implemented only in the package that writes the supertrait's `impl`. | Proving added clauses requires the method body, and modular verification never inspects another package's bodies ([Versions](#versions)). |
| A conditional `impl` of a restating subtrait adds its clauses under the `impl`'s bounds. | `Skip`'s `next` proves decreasing `remaining()` under `Source: FiniteCursor`, matching a `when` clause. |
| A restated method adds only `ensures` and `cost`, and has no body. | Callers through the supertrait keep their obligations, and a body would give one method two implementations. |
| A trait can require other traits. | Laws can then span traits: `Ordered` requires `Equal` so `agrees_with_equal` relates `compare` to `==`. |
| `Hash.hash` returns the updated `Hasher` instead of mutating it. | Specifications cannot call functions with `mut` parameters, so returning `Hasher` lets the contract of `hash` state that it writes exactly the words of `encoding`. |
| A type has one `impl` of each trait. | Two traits that both require `Equal` share that `impl`, preventing the diamond problem. |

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
| The equality of an opaque type outside its package | External callers cannot see its fields, so equality cannot expose structural identity. |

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
| Inaccessible methods are filtered out before candidate selection. | Adding or renaming a private or `internal` method cannot break callers outside its scope, though one call can resolve differently inside and outside that scope. |
| Two candidates for one name are an error, never a silent choice. | Unlike Rust, where inherent methods shadow traits, adding a method never silently changes an existing call; it either succeeds or reports both candidates. |
| An `Array` has the read-only and `mut` methods of `List` for its element type. | `Array` converts to a range of its elements, avoiding duplicated forwarding methods and re-proven contracts. |
| An `Array`'s own method hides the `List` method of the same name. | `Array` can specialize for a constant length, and both types live in one package. |
| Naming a trait method as a value produces the lambda that calls it. | It inherits the method's dispatch, capabilities, contracts, and costs uniformly. |

### Dispatch

**Trait dispatch is always static; there are no trait objects** (like Rust's
`dyn Trait` or Go's interfaces). Because a program is compiled as a whole,
heterogeneous collections use an explicit sum type instead: `match` is
exhaustive, each arm uses its concrete `impl`'s full contract, and values
require no heap boxing.

| Need | Use |
|---|---|
| One type, known at the call site | A generic parameter with a bound |
| A closed set of alternatives | A sum type |
| An open set, mixed in one collection | A program-declared sum type that implements the trait via `match`, passed as a type parameter to storing libraries |
| An implementation chosen at run time | A capability and `provide` |
| A callback | A function value |

Sum types are written explicitly rather than synthesized from all `impl`s,
because synthesizing one would let adding an `impl` change type layouts in
unrelated code. Omitting trait objects also avoids duplicating view,
`Copyable`, capability, and object-safety rules across a second kind of
type, at the cost of a type parameter on libraries that store heterogeneous
values.

## Tests

Rules: [Tests](SPECIFICATION.md#tests).

**Proofs gate tests.** A failed proof is a compile error, so `truss test`
and `truss run` refuse to execute code whose proofs fail. Unfinished proofs
use `todo`, which `truss check --holes` lists and release builds reject. Test
builds keep constant-time runtime checks on primitive operations (even proven
ones) so tests stop cleanly instead of hitting undefined behavior behind a
`todo` hole, and test results never depend on proof state.

**No contract clause is evaluated at run time.** Checking a `requires` at
run time would duplicate the proof's work at the clause's asymptotic cost
(for example, making `binary_search` linear by re-checking sortedness).

| Rule | Reason |
|---|---|
| A test with `uses` is external: it gets real implementations and is never cached. | Its result depends on the world, and any isolation (such as a scratch directory) is written explicitly via narrowing. |
| A test declares `Panic` and `RunForever` like any function; a test declaring only those is deterministic. | Neither panics nor non-termination depend on external state, so the result stays cacheable. |
| A test cannot expect a panic. | Panics are bugs, not expected behavior (which uses `Result`). Invalid preconditions fail at compile time; testing a crash runs the binary through `Processes`. |

[Shared state](#shared-state) explains how tests of concurrent code stay
deterministic.

## Proofs

Rules: [Proofs](SPECIFICATION.md#proofs).

**Verification is modular.** The prover checks each definition against only
the signatures it calls, keeping proofs small, stable, and *O(change)*.

**Proof checking is deterministic.** The solver's version and tactic are
pinned and limits are measured in deterministic steps rather than wall-clock
time, so proofs give the same result on every machine regardless of load.

| Rule | Reason |
|---|---|
| Each obligation goes to an automated solver, as in Dafny. | Programmers write manual proof steps only where automation falls short. |
| Every query names the tactic that the solver runs. | Z3 otherwise selects a tactic from the theories of the query, and its tactics for queries of arithmetic alone abandon an attempt after a timeout, so a proof would pass or fail with the machine's load. |
| Proofs use ordinary Truss syntax (`match`, `if`, calls, and `assert`). | Programmers and LLMs already know the syntax. |
| Universal introduction is a theorem call inside a quantifier's body. | The quantifier states the conclusion directly, avoiding a second statement form (*one spelling*). |
| Proofs are verified independently of code generation and tests. | Editing a proof re-checks proofs without rebuilding or rerunning tests, and reviewers trust checked signatures without reading proof bodies. |
| There is no `assume`. | An unproven assumption could hide overflow or panics absent from the signature; unready claims belong out of the signature instead. |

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
| An `impl` method depends on functions called by its trait's and restating subtraits' contracts. | The method assumes the trait's `requires` and proves restated clauses, so omitting those edges would allow indirect cycles. |
| Generic type invariants are checked for cycles at instantiation, following field types once per chain. | A generic type sees no concrete `impl`s on its own; tracking only methods the invariant calls catches cycles, falling back to all bounded methods for non-regular recursive types. |
| An `impl`'s law proofs depend on the functions those laws call. | Without that edge, mutually dependent traits such as `Equal` and `Ordered` could prove false laws from each other. |

**Callers see only a callee's contract, never its body.** A pure predicate
such as `is_sorted` exposes its definition in `ensures`:

```truss
fn is_sorted(items: List[Int64]) -> Bool
  ensures result == (forall index in 1..items.length() => items[index - 1] <= items[index])
```

This keeps dependencies explicit in signatures and isolates body edits to
re-proving the function alone (as with Verus's `exec fn`), without needing
a separate specification-only twin function.

**Closed facts that the solver cannot derive use `assert ... by evaluation`.**
Like Lean's `native_decide`, it evaluates a closed constant expression when
checking code, which handles computed data such as verifying that a lookup
table is sorted. Making evaluation explicit at constant declarations and
assertions prevents a compatible patch release of a dependency from breaking
proofs that never opted into evaluation. Its condition follows the same
pure-expression rule as constants and defaults.

| Rule | Reason |
|---|---|
| Trait and `impl` methods are also known only by their contracts. | Editing a provided or `impl` body never changes facts callers rely on; it re-proves only that method and its `impl`'s laws. |
| A clause applies only where every name it mentions is visible. | An `ensures` reading fields of an opaque type holds inside its package and nowhere else, preserving encapsulation in proofs. |
| `modifies` is explicit and never inferred from the body. | Inferring frame conditions would make callers' proofs depend on callees' bodies, breaking modular verification and compatible upgrades. |
| `modifies` names the parts that change, not the parts that are kept. | Adding a field to a type then defaults to unchanged in existing functions, matching Boogie, Dafny, and ACSL. |
| `modifies` belongs to a function, never to a type's field. | A generic function such as `replace[T](target: mut T, value: own T)` replaces any value without knowing its fields, so per-field immutability would break modular generic proofs. |
| `modifies` also governs disjoint field borrows across `mut` calls. | Because the compiler already checks every `modifies` clause, a call reads the whole `mut` argument and mutates only the listed parts, keeping views of disjoint unmodified fields live without separate borrow-splitting annotations. |
| Public `requires` and `cost` name only public definitions; `ensures` may name private functions. | Callers in other packages must see `requires` and `cost`, while package-private `ensures` help internal callers. |
| A function cannot assert facts about itself or its own constants by evaluation. | The proof would otherwise prove its own `ensures` from an evaluation that assumes it. |
| Bit-level facts use `assert ... by bit_vector`. | Bit-blasting is slow on general queries, so only opt-in assertions use it, as with Verus's `by (bit_vector)`. |
| Quantifiers over ranges and collections are also runnable expressions. | The binder carries its range for the body, eliminating separate `all` and `any` library methods (*one spelling*). |

### Writing specifications

Rules: [Writing specifications](SPECIFICATION.md#writing-specifications).

| Rule | Reason |
|---|---|
| Functions called in specifications must be pure (or have value-conditioned capabilities proven at the call). | Functions that may diverge or crash have no well-defined mathematical value and would make the logic unsound. |
| Specifications evaluate left to right. | Guards such as `index < items.length() && items[index] > 0` are well defined. |
| `==>` is built in and binds more loosely than `&&` and `\|\|`. | Implication is the most common specification form (as in Dafny), and `!a \|\| b` obscures it. |
| Integer arithmetic in specifications is exact (arbitrary precision). | Prevents overflow bugs in contracts and allows `decreases high - low` to go negative so the prover can reject it. |
| `Integer` converts implicitly where a built-in integer is expected. | The range-fit obligation is still proven at compile time. |
| Proof-only functions use `proof fn`. | Separates the runtime interface from proof helpers in source and docs, allows proof-only functions over runtime types, and avoids silently changing a function's kind when its signature types change. |
| A `proof fn` may be marked `transparent` to expose its body as an `ensures` clause. | Most `proof fn` definitions are named specifications that would otherwise duplicate their body in `ensures`. Keeping transparency explicit and restricted to `proof fn` prevents accidental unfolding of constructive witnesses and preserves modular verification for runtime code. |
| Float arithmetic in specifications follows IEEE 754. | Exact real arithmetic would not match hardware results, making real float code unprovable. |

**Types expose mathematical models to specifications via `Model`.**
Contracts over whole collections need a mathematical value to reason about;
stating "`push` appends an element" with `length()` and indexing alone
requires quantifiers everywhere, and a collection's `Equal` may not be
identity. The prelude therefore provides specification-only mathematical
types such as `Sequence`, so `List.push` can state
`identical(self.model(), old(self.model()).append(item))`.

| Rule | Reason |
|---|---|
| Equality on mathematical types is identity. | Lets the prover substitute through models even when a collection has a custom `Equal`. |
| Opaque types provide models. | Other packages reason about them through their models without accessing fields. |
| `identical(a, b)` is distinct from `==`. | Generic contracts need identity without requiring `Equal`, and custom `Equal` (such as on an unsorted-list set) is an equivalence relation rather than identity. |

### What proofs do not model

Mutable value semantics lets proofs reason purely over values without
modeling a heap or execution timeline. The following features would require
heap or temporal models and are intentionally omitted:

| Not modeled | Reason, or the section that gives it |
|---|---|
| Capability state across calls (e.g., a monotonic counter or channel message order) | Modeling cross-call state requires ghost state or tracked permissions, as in Verus or Iris. Truss proves only each shared type's invariant across individual updates ([Shared state](#shared-state)). |
| Stored `mut` access (mutable cursors, returned mutable views, or records holding them) | [Views](#views): `mut` access is never stored. |
| Code that runs after a borrow ends | [Mutable borrows](#mutable-borrows) |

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

`echo expr` prints a value from pure code without requiring `uses`. Proofs
and cost clauses treat `echo expr` as `expr` so adding debug output never
affects compilation or verification, and release builds reject reachable
`echo` expressions so debug output cannot ship.

## Modules and visibility

Rules: [Modules and visibility](SPECIFICATION.md#modules-and-visibility).

| Rule | Reason |
|---|---|
| `use` imports a module, never a name. | Every name from another module shows its origin, and two modules can both define `ParseError`. |
| There are no import aliases. | An alias would let one definition go by different names in different files. |

### Module paths

Rules: [Module paths](SPECIFICATION.md#module-paths).

**A module is a directory whose files share one namespace,** like a Go
package or a Swift module. Splitting a module across files requires no path
prefixes between sibling files, whereas file-level modules force prefixes on
every internal call. Each file keeps its own `use` lines so its external
dependencies remain visible at the top of the file.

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
| No definition can have a prelude name. | A prelude name always means one thing, so the prelude includes only names that programs write far more often than they define, such as `Result`, and omits common user names such as `Pair`, `Path`, and `Range`. |
| A trait that gives a type syntax is written with its module, as in `core.Index`, `core.Cursor`, `core.Add`, and `text.FromTemplate`. | Only the author of a collection, number, or tag type names such a trait, and names such as `Index`, `Cursor`, `Model`, and `Template` are ones that programs want for their own types. The compiler finds the trait of `[]`, `for`, an operator, a literal, or a tagged template by its path, so the syntax needs no `use`. |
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
instead of the O(n) of shifting every later entry. The order depends on no
hash, so it never varies from run to run, and tests stay deterministic and
their results can be cached.

**A `Map` resists hash flooding with a seeded hash.** `core.Hasher` is a
universal family whose member is chosen by `core.seed()`, which the runtime
draws when the program starts. A program that does not know the seed cannot
choose keys that share a home, and
`universal_hashing.pair_collision_bound` bounds the fraction of seeds under
which two given keys do. From that bound, the lookups, insertions, and
removals of a `Map` state `cost expected` bounds: the expected number of
keys that share a key's home is constant. Their plain bounds hold for every
seed and are linear in the number of entries. `TRUSS_SEED` makes a run
repeatable, and allocation counts do not depend on the seed, since both
lists grow with the number of entries alone.

| Rule | Reason |
|---|---|
| A `Map` is one list of entries in insertion order and one list of chain heads, a power of two at least the number of entries. Each entry stores its key, its value, its full hash, and a link to the next entry of its chain: that entry's index plus one, or zero at the chain's end. | This is the layout of PHP 7's arrays. A lookup reads one head and walks entries of one dense list, comparing the stored hash before it calls `Equal`. An insertion appends the entry and links it at its head, allocating nothing beyond the amortized growth of the two lists. Growth relinks every entry from its stored hash, so it calls `hash` on no key. |
| The number of heads is two to the power `home_bits`, and the code computes a home as `hash - ((hash >> home_bits) << home_bits)`. | Proofs state a home as `hash % heads.length()`, the form that the collision bound uses. The prover derives that remainder from the integer meaning of the two shifts, and C compilers turn them into one mask. A remainder by the stored length would be a 64-bit division, and the prover cannot relate `&` on 64-bit integers to `%`. |
| Keys that share a home are chained, not probed. | The expected length of a chain is the number of keys that share a home, which the pairwise collision bound of a universal family bounds. Linear probing needs 5-independent hashing for an expected constant cost, and the polynomial hash of a string is not 5-independent. |
| A chain links its entries in decreasing index order. | Each link then names the latest earlier entry of its home, a fact about one entry and the entries between it and its link, which the prover checks without reasoning about reachability. A walk ends because the indices decrease. An insertion appends the latest entry, which becomes the head of its chain. A removal first detaches the last entry, which always heads its chain, then unlinks the removed entry and links the moved one where its new index falls in its chain. |
| `Map` promises no worst case below linear, and `Hash` declares no order. | With only `==` and a hash, n keys that share a home take n comparisons to search. A worst case of O(log n) needs an order that breaks ties between equal hashes, such as a balanced tree for each crowded home ordered by a method that every key type writes. Such trees make lookups and insertions slower and insertions allocate, to guard against crowding that the seeded hash makes improbable. |
| `Hash` requires `Encode`, whose `encoding` gives the words that `hash` writes, and whose laws require that the encoding of one key is never a prefix of the encoding of an unequal key. | A hash function, seeded or not, can separate two keys only if they write different words. Before this law, `String` wrote its length after its bytes and `List` before its elements, so the records `("\0", [])` and `("", [0])` of a `String` and a `List[UInt64]` wrote the same words, and a hand-written `hash` could skip a field: such keys collide under every hash function. Distinct encodings alone do not survive concatenation, but prefix-free ones do, so a derived record's encoding is prefix-free when its fields' encodings are. |
| The laws of `Encode` state that `encoding` agrees with `==` and is injective, and that two encodings that are not identical diverge. They do not state that unequal values diverge. | The prover instantiates a law on each term that matches its trigger. A law whose premise is `!(first == second)` triggers on every `==` between keys, and a proof about a `Map` holds many: each instance unfolds `encodings_diverge` and `starts_with` over two encodings, and simple proofs about the map's index reached the solver's step limit. A law on identical encodings triggers only where a proof compares encodings. The two laws together still give the divergence of unequal values. Each states its condition in its body, not in a `requires`, because a proof of a law assumes its `requires` in every assertion: a disequality of two encodings there made the solver compare the encodings of every pair of variants of a large sum. |
| `encoding` and its laws belong to `Encode`, a trait of their own. | A recursive type's `encoding` calls `encoding` on its parts, which assumes the laws of their impl. If those laws were `Hash`'s, they would depend on the contract of `hash`, and the contract of `hash` reads `encoding`: a circular proof. `Ordered` and `Equal` are separate traits for the same reason. |
| `get_mut` and `get_or_insert` return a mutable borrow of a value alone. | The borrow leaves the key, hash, and link of its entry untouched, so the index stays valid whatever the caller writes. |
| `Hasher.write_bytes` writes the length, then the bytes packed eight to a little-endian word, the last word padded with zeros. `String` encodes its bytes the same way. | The hash spends one multiplication modulo 2^61 - 1 on each 32-bit half of a word. A byte in a word of its own cost two multiplications, one of them on a high half that is always zero. The length keeps the encoding prefix-free: two encodings of different lengths differ in their first word, and two of the same length have the same number of words. |
| The hasher evaluates one word, or four words, in one step, with powers of the seed's point. | Horner evaluation is one chain of dependent multiplications, each waiting for the reduction before it. A step multiplies the state by a power of the point and each half word by its own power. The products of the half words do not depend on the state: the step sums them in 128 bits and folds the sum below 2^64, then adds the state's product and reduces modulo 2^61 - 1 once, so one multiplication and one reduction wait for the state. A call computes the square of the point, and the powers up to the eighth only for 32 bytes or more, which four-word steps repay. The step computes the same polynomial as Horner evaluation, so `pair_collision_bound`, on which the map's expected costs rest, still holds. |
| `retain` on `Map` and `SortedMap` passes key and value as two parameters. | `Map` has no `Entry` struct to lend, avoiding copies and sharing one callback shape across both map types. |

### Conventions

| Convention | Reason |
|---|---|
| Methods are declared once on `List` or `String` with read-only `self` when ownership is unnecessary. | Views inherit read-only methods, `Array` inherits `List` methods ([Method lookup](#method-lookup)), and `modifies self[..]` lets in-place methods accept ranges. |
| Methods shared by all integer types or both float types live in a sealed trait. | Generic code can call them under a bound, and one contract applies to every conforming type. |
| `FloatingPoint` is sealed to `Float32` and `Float64`. | Generic code over `FloatingPoint` can rely on IEEE 754 semantics for `Bits`, `is_nan`, and `ieee_` comparisons. |
| A capability declares only primitive operations. | A narrowing implementation or a fake has few methods to write. |
| Collection callbacks state element membership in their `requires`. | Callers' invariants over all elements propagate into a lambda only if the callback's function type states that its argument belongs to the collection. |
| Every failure of the operating system is a `SystemError`. | Code that reads a file and sends it over a connection handles one error type. |
| Text in an embedded language is a tagged template, and a `processes.Command` is a program and a list of arguments. | Neither is a string that is passed to an interpreter, so neither allows an injection. |

## Packages

A package is the unit of every boundary that Truss checks: paths, `internal`
and `opaque`, the homes of methods and `impl`s, grants, and versions.

| Rule | Reason |
|---|---|
| A package is not a unit of building. | Results are cached per definition, so splitting a package makes no build faster. A package is split only where a boundary should be checked. |
| A project lists no members. | A member list is one more file every agent adding a package must edit, creating merge conflicts (*parallel agents*). |
| A dependency names a package, never a path to it. | Moving a directory breaks no dependency. |
| The project's manifest gives the directory of each package outside the project in `[paths]`, relative to the manifest. | A build holds one package of each name, so a package's directory is a fact about the build. Written once, it cannot differ between two packages that depend on it, and moving the package changes one line. |
| A dependency that neither the project nor its `[paths]` provides is a registry package, whatever its name. | Where a package comes from is a fact about the build, so moving a package between the registry and the project renames nothing. The build reads only the directories that the project's manifest names and the versions that the lock file names, so no package enters the build unnamed. |
| A project's package replaces the registry's package of the same name. | Lets a project patch a dependency locally before an upstream fix ships, with the patch visible in review. |
| A package's name is one or more parts joined by `.`, such as `acme.graphics.geometry`. | Related packages can share a prefix, and a path still starts with its package's whole name. |
| No package name in a build is a proper prefix of another. | Every module path then names at most one package. With the packages `a.b` and `a.b.c`, the path `a.b.c.d` would be ambiguous: it could be the module `c.d` of `a.b` or the module `d` of `a.b.c`. |

### Versions

**A build holds one version of each package,** so every path names one
unique type. Allowing multiple versions of a package causes Rust's "expected
`Vector`, found `Vector`" mismatch.

**Dependency resolution uses minimal version selection (as in Go).** A build
picks the highest minimum version required across the dependency graph,
never silently pulling a newly published release before anyone has reviewed
it.

| Rule | Reason |
|---|---|
| There are no version ranges and no solver. | Range resolution is NP-complete and changes as packages are published; minimal version selection is deterministic from the lock file alone. |
| Two edits to a lock file merge by taking the higher version of each package. | A solver's lock file cannot be merged without re-solving (*parallel agents*). |
| A release may change a function's result within its contract. | Fixes can ship without breaking compatibility; guarantees callers rely on belong in `ensures`. |

### The registry

| Rule | Reason |
|---|---|
| A package is published as its source. | The code that a reviewer reads in the registry is the code that compiles. |
| The registry keeps an append-only public log of the hash of every version, as Go's checksum database does. | The registry cannot serve different source under the same version. |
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
| Startup checks required CPU features before `main`, exiting with status 126. | Names the missing feature and highest supported level instead of crashing with an illegal instruction, letting an agent fix the manifest in one line. |
| The level is set in the project manifest, not an environment variable or dependency. | A program has one target level, recorded reproducibly in the project. |
| A manifest names a level, never a CPU or individual feature. | The four levels form a closed, stable set that startup checks cover completely. |
| ARM64 targets ARMv8.0 on Linux and Apple silicon on macOS. | Raising Linux to ARMv8.1 adds atomics at the cost of excluding Cortex-A72 hardware such as the Raspberry Pi 4. |

## Omitted features

| Feature | Reason |
|---|---|
| Comments | [Comments](#comments) |
| Numeric literal suffixes | [Number literals](#number-literals) |
| Indexed tuple field access (`value.0`) | [Tuple types](#tuple-types) |
| Type aliases | A type name always means one type. |
| A garbage collector, lifetimes, stored references, and mutable global state | [Values and ownership](#values-and-ownership) |
| Destructors | [Handles](#handles) |
| Generators and coroutines | [Mutable borrows](#mutable-borrows) and [Loops](#loops) |
| Stored closures that mutate captured variables, trailing lambdas, short lambda forms, and implicit lambda parameters | [Lambdas](#lambdas) |
| Overloading (by parameter type or receiver mode) | [No overloading](#no-overloading) |
| `into()` | Rust infers the target of `into()` from context, which is a common source of inference failures. A conversion names its target, as in `Int64.from_integer(count)`. |
| `++`, `--`, and chained comparisons | [Operators](#operators) |
| A string concatenation operator | [Strings](#strings) |
| Exceptions and catching a panic | [Failure](#failure) |
| `exit` | [Capabilities](#capabilities) |
| `async` | [Concurrency](#concurrency) |
| A `parallel` block | [Concurrency](#concurrency) |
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
