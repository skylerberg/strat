# Rust lifetime patterns in Truss

This corpus collects the Rust patterns that need an explicit lifetime,
translates each one to Truss, and checks both versions with their compilers.
It answers one question: which programs does Truss's ownership model, which
has no lifetime parameters, fail to express?

Every result below comes from `rustc 1.93.1` (edition 2024) and the main
checkout's stage0 `truss` at `aa9187ffd`.

## Layout

| Path | Contents |
|---|---|
| `patterns/NN-name/pattern.rs` | The Rust pattern, accepted by `rustc` |
| `patterns/NN-name/*.rs` | A Rust variant; some are rejected by `rustc` to show a limit of Rust itself |
| `patterns/NN-name/direct/` | The closest Truss translation |
| `patterns/NN-name/workaround/` | A rewrite that `truss check` accepts, when `direct` is rejected |
| `patterns/NN-name/*-control/` | A program that must be rejected, which shows that the checker tracks the views in the accepted translation |
| `soundness/` | Two programs that `truss check` accepts and that read freed memory when run |
| `check.sh [filter]` | Checks every Rust file and Truss package whose directory name contains `filter`, and prints one line per pattern |

`check.sh` runs `rustc` and the `truss` on `PATH`, or the one that `TRUSS`
names. It writes each compiler's output to `result.txt` in each package and
to `NAME.result.txt` beside each `NAME.rs`; git ignores both. The programs
with a `main`, `soundness/*/run` and the `no-growth-control` and
`owned-keys-control` beside the second one, run with `truss run -C DIRECTORY`.

## The rules under test

A lifetime answers a question about a reference. Truss answers each question
with a fixed rule instead of an annotation:

| Question a lifetime answers | Truss's rule |
|---|---|
| Which arguments does a returned view view? | Every read-only or view argument that is not `Plain`, and every `mut` argument. |
| Does a method's result view the receiver, or what the receiver views? | What the receiver views when the receiver is `Plain`, such as a record of views and integers. The receiver itself otherwise. |
| Which source does one field of a record view? | Every source of the variable that holds the record: the checker tracks views per variable, not per field. |
| May a value hold `mut` access? | No. `mut` access lasts for one call, iteration, or statement. |
| May a closure that captures a variable outlive the call it is passed to? | No. A capturing lambda is a view of the variables it captures. |
| May a type parameter stand for a view? | Yes, unless it is bounded by `Storable`. Generic code treats a value of a type parameter as holding no view. |

## Results

| Verdict | Meaning | Patterns |
|---|---|---|
| Clean | The direct translation is accepted, needs no annotation, and has Rust's semantics. | 21 |
| Clean when the holder is `Plain` | Accepted while the record that holds the view owns nothing; rejected once it owns a `List` or `String`. | 2 |
| Over-approximation | Rejected because a rule above is coarser than the Rust lifetime; a rewrite returns `Plain` data or splits a variable. | 7 |
| By design | Truss forbids the construct, such as stored `mut` access or a stored capturing closure; the workaround is a different structure. | 9 |
| Same as Rust | Neither language accepts the construct in safe code. | 1 |

Two programs are accepted and unsound; see [Soundness bugs](#soundness-bugs).

| # | Rust pattern | Why Rust needs a lifetime | Truss verdict | Truss form or workaround |
|---|---|---|---|---|
| 01 | `longest<'a>(x: &'a str, y: &'a str) -> &'a str` | Two reference parameters defeat elision. | Clean | `-> view String` borrows both arguments. |
| 02 | `before<'a>(text: &'a str, delimiter: &str) -> &'a str` | The result views one of two parameters. | Over-approximation | The result also borrows `delimiter`, so the caller cannot reuse its delimiter buffer or return the results. Return an offset and slice in the caller. |
| 03 | `first_word<'a>(text: &'a str, diagnostics: &mut Vec<String>) -> &'a str` | The result must not borrow the `&mut` argument. | Over-approximation | The result borrows `mut diagnostics`. Return an offset. |
| 04 | `Searcher::find<'h>(&mut self, haystack: &'h str) -> Option<&'h str>` | The result views the argument, not `self`. | Over-approximation | The result borrows `mut self`, so a loop cannot keep matches. Return a `Span`. |
| 05 | `fn category(&self) -> &'static str` on a struct with a `String` | The result views a literal, not `self`. | Over-approximation | The result borrows `self`. Return a `Plain` enum and map it to text. |
| 06 | `struct Excerpt<'a> { part: &'a str }` | A field holds a reference. | Clean | `type Excerpt(part: view String, line: UInt64)` |
| 07 | `struct Pair<'k, 'v>` with `fn key(&self) -> &'k str` | Two fields view two sources of different lifetimes. | Over-approximation | `pair.key` views both sources. Keep the key in its own variable. |
| 08 | `impl<'a> Parser<'a> { fn rest(&self) -> &'a str }` | The result outlives the parser. | Clean when the holder is `Plain` | Rejected (`owning-parser`) once `Parser` owns `errors: List[String]`. |
| 09 | `impl<'a> Lexer<'a> { fn next_token(&mut self) -> Option<Token<'a>> }` | Tokens outlive each `&mut self` call. | Clean when the holder is `Plain` | Rejected (`direct`) once `Lexer` owns `diagnostics: List[String]`. Keep owned state out of the lexer (`plain-lexer`). |
| 10 | `struct Emitter<'a> { out: &'a mut String }` | A field holds `&mut`. | By design | The emitter owns the `String` and gives it back; `nested` takes a callback. |
| 11 | `struct Checker<'a> { symbols: &'a Map, diagnostics: &'a mut Vec }` | A context bundles shared and `&mut` references. | By design | The record holds the views; each method takes `diagnostics: mut List[String]`. |
| 12 | `struct Slot<'a, T> { value: &'a T }` with `T: 'a` | A generic field holds a reference. | Clean | `type Slot[Value](value: view Value, hits: UInt32)` |
| 13 | `fn escape<'a>(input: &'a str) -> Cow<'a, str>` | The result may borrow or own. | Clean | `type Text = Borrowed(text: view String) \| Owned(text: String)` |
| 14 | `Result<Record<'a>, ParseError<'a>>` from a zero-copy parser | The value and the error borrow the input. | Clean | A hand-written parser works. `derives serialization.Deserialize` rejects a `view String` field (`derived`). |
| 15 | `RequestBuilder<'a>` with `fn header(self, name: &'a str, value: &'a str) -> Self` | The builder accumulates borrowed parts. | Clean | `fn Request.header(own self, name: view String, value: view String) -> Request` |
| 16 | `collect_words<'a>(text: &'a str, out: &mut Vec<&'a str>)` | The out parameter's element lifetime ties to `text`. | Clean | `text: view String, out: mut List[view String]` |
| 17 | Recursive `names<'a>(tree: &'a Tree, out: &mut Vec<&'a str>)` | The same, through recursion. | Clean | `tree: view Tree, out: mut List[view String]` |
| 18 | `syn`'s `Visit<'ast>` with `FunctionNames<'ast> { names: Vec<&'ast str> }` | The visitor stores references to the tree. | Clean | Both an inherent method and a trait method that takes `name: view String` (`trait`). |
| 19 | `keep_longest<'a>(longest: &mut &'a str, candidate: &'a str)` | A `&mut` to a reference, assigned a reference. | Clean | `longest: mut view String, candidate: view String` |
| 20 | `impl<'a> Iterator for NonEmpty<'a> { type Item = &'a String }`; `impl<'a> IntoIterator for &'a Bag` | Items outlive each `next`. | Clean | A `Plain` cursor of views; `impl core.Iterable for Bag` (`iterable`). |
| 21 | `Walk<'a> { stack: Vec<&'a Tree> }` | The stack holds references to the tree. | Over-approximation | `List[view Tree].pop()` returns a view of the list, so pushing children back is self-referential. Recurse with an out parameter (`workaround`). A lambda cannot accumulate views (`closure-accumulator`). |
| 22 | `fn longer_than<'a>(words: &'a [String], minimum: usize) -> impl Iterator + 'a` | A returned iterator captures a filter closure. | By design | A named cursor type holds `minimum` as a field. |
| 23 | `LendingIterator` with `type Item<'a> where Self: 'a` | Items view the iterator's own buffer (needs GATs). | Clean, but unsound in `for` | `impl core.Cursor` with `type Element = view String` returning `Some(self.buffer)`. A `for` loop lets an element outlive the next `next()`; see [Soundness bugs](#soundness-bugs). |
| 24 | `IterMut<'a> { next: Option<&'a mut Node> }` | The iterator stores `&mut` into the list. | By design | Internal iteration: `fn Stack.update_each(mut self, update: (fn(mut Int64) ...))`. |
| 25 | `WindowsMut<'t>` lending `&mut [T]` windows | Overlapping `&mut` items need GATs. | Clean | A positional loop passes `mut items[start..start + 2]` to a `modifies pair[..]` function. |
| 26 | `fn label<'m>(names: &'m mut HashMap, key) -> &'m mut String` with a conditional return | NLL problem case #3: `rustc` rejects the `match`-and-insert form. | Clean | A lending method lends from both branches of an `if`. |
| 27 | `fn find_mut<'a>(tree: &'a mut Tree, name: &str) -> Option<&'a mut Tree>` | Two reference parameters; the result is `Option<&mut>`. | By design | A lent part is a place, so `lends mut Option[Tree]` cannot be written. `Tree.update(name, change: fn(mut Tree))` returns whether it found the node. |
| 28 | `Transaction<'c> { connection: &'c mut Connection }` with `Drop` | A guard holds `&mut` until it is dropped. | By design | `Connection.transaction(body: fn(mut Connection) -> Result)`, as `standard.sqlite` does. |
| 29 | `Node<'a> { edges: RefCell<Vec<&'a Node<'a>>> }` | Nodes reference each other in a cycle. | By design | Indices into a `Graph`. |
| 30 | `struct Document { text: String, words: Vec<&str> }` | A field views another field. | Same as Rust | Spans (`spans`), or a buffer that the caller owns: `fn load(buffer: mut String, ...) -> Words` (`caller-owned-buffer`). |
| 31 | `Interner<'a>::intern(&mut self, text: &str) -> &'a str` over an arena | The result outlives the `&mut self` borrow. | Over-approximation | The view borrows the interner. Return a `Symbol` and resolve it on use. |
| 32 | `trait FromInput<'a> { fn from_input(input: &'a str) -> Option<Self> }` | The implementing type borrows the input. | Clean | `fn from_input(input: view String) -> Option[Self]`, generic `parse_lines[Item: FromInput]`. |
| 33 | `key: impl for<'a> Fn(&'a T) -> &'a K` | A higher-ranked bound lets the key borrow its argument. | Clean | `key: (fn(Item) -> view Key uses generic Granted)`. `sort_by_key[view String](fn(p) { p.name })` works; `rustc` rejects `sort_by_key(\|p\| &p.name)`. |
| 34 | `Bus<'a> { handlers: Vec<Box<dyn FnMut(&str) + 'a>> }` | Stored closures capture borrowed state. | By design | A sum type of handlers, and an `Effects` record passed `mut` to `publish`. |
| 35 | `fn matcher<'a>(word: &'a str) -> impl Fn(&str) -> bool + 'a` | A returned closure captures a borrow. | By design | `type Matcher(word: view String)` with a method. |
| 36 | `T: 'static` for stored values | Stored values must not borrow. | Clean | `[Value: Storable]`; `Cache[view String]` is rejected (`view-control`). |
| 37 | `thread::scope` and a helper over `Scope<'scope, 'env>` | Threads borrow locals. | Clean | `concurrent { ... }` branches read outer places. |
| 38 | `for<'c> FnOnce(&'c mut Connection) -> BoxFuture<'c, R>` | A future borrows the callback's argument. | Clean | A blocking callback `fn(mut Connection) -> Output`. |
| 39 | `BrandedList<'id, T>` and `Index<'id>` | An invariant lifetime brands indices as checked. | Clean | A type invariant `forall i in 0..chosen.length() => chosen[i] < items.length()`, proved, with no `unsafe`. |
| 40 | `impl Display for Listing<'_>` over `&'a [String]` | An adapter borrows the data it formats. | Clean | `impl Display for Listing` on a record of views. |

## Findings

The rejected patterns fall into three distinctions that a lifetime expresses
and that a Truss signature cannot. Two of the three also have an unsound case,
where the checker approximates in the unsafe direction.

### A result views a subset of the arguments

Patterns 02, 03, 04, and 05. A returned view borrows every non-`Plain`
argument, and the rule exempts only `Plain` arguments such as indexes. The
arguments that matter are rarely `Plain`: a delimiter `String`, a
`diagnostics` list, a searcher's scratch buffer, a receiver that owns a
`String`. The caller then cannot mutate or drop those arguments while the
result is live. A loop that collects results and reuses one argument is
rejected with `ownership.mutated_while_viewed`, and returning the results
is rejected with `ownership.view_escapes` when the extra argument is a local.

The workaround returns `Plain` data, an offset or a `Span`, and lets the
caller take the view from the one argument it views. The proof obligation
moves into an `ensures` clause: the offset is in bounds and on a character
boundary. Truss could close this gap by naming the viewed parameters in the
signature, such as `-> view String of text`, which is a lifetime that names
parameters instead of regions.

### A method's result views what the receiver views, not the receiver

Patterns 08, 09, and 31. Rust writes `impl<'a> Lexer<'a> { fn next_token(&mut
self) -> Token<'a> }`: the token outlives the `&mut self` borrow because it
views the source, not the lexer. Truss gets this right only when the lexer is
`Plain`. The checker then passes it as a copy, and the result views what the
copy views (`Copy_of_view_in`). Once the lexer owns a `List[String]` of
diagnostics, a buffer, or a map, the result borrows the lexer, so the caller
cannot keep a token while it lexes the next one.

This case falls on compiler front ends. A lexer or parser that owns its
diagnostics must keep them in a separate `mut` parameter so that the holder
stays `Plain`. An interner cannot hand out views that outlive the next
`intern` call; it hands out a `Symbol`, as rustc does.

Pattern 07 is a smaller form of the same gap. The checker tracks views per
variable, so `pair.key` views the sources of every field of `pair`.

### A view carried by a type parameter is a view of its container

Pattern 21. `List[view Tree].pop()` returns `Option[view Tree]`, and the
caller treats the result as a view of the list. In Rust, `Vec<&'a Tree>::pop`
returns `&'a Tree`, whose lifetime belongs to the element type and is
unrelated to the `&mut self` borrow. The Truss rule rejects an explicit
worklist of views: a tree iterator, a depth-first search, or the
`reachable` walk of a graph. Pushing a popped view's children back onto the
same list is rejected as `ownership.self_referential`. Indexing does not have
this gap, because an element is a place.

Parametricity suggests a fix that needs no annotation. A function generic in
`Element` cannot create a view of its argument and return it as an `Element`.
A result whose declared type mentions `Element` but no `view` can only carry
the views that the `Element` values it was given already held. The result of
`List[Element].pop` could therefore view what the list's elements view, not
the list itself.

The argument does not extend to an associated type that an `impl` chooses.
`core.Cursor.Element` is `view String` in a lending cursor that returns its
own buffer, so that cursor's elements do view the cursor. This is the
distinction Rust draws between `Iterator` and a lending iterator. Generic code
over `Source: core.Cursor` cannot tell the two apart, and `Peekable` stores a
`Source.Element` in its own fields. Truss would need the distinction stated
somewhere: two cursor traits, or a bound that says a cursor's elements do not
view it.

### Stored `mut` access

Patterns 10, 11, 24, 27, and 28 are by design. Each Rust version stores
`&'a mut`: an emitter or formatter, a context with a diagnostics sink, a
mutable iterator, an `Option<&mut T>` search result, a transaction guard.

| Rust construct | Truss replacement | Cost |
|---|---|---|
| `struct Emitter<'a> { out: &'a mut String }` | The record owns the `String`, and the caller moves it back out | Two moves per use |
| Context holding `&'a mut Vec<Diagnostic>` | Views in a record; the sink as a `mut` parameter of each method | One more parameter on every method |
| `IterMut<'a>` over a linked list | `update_each(mut self, update: fn(mut Int64))` | The caller cannot stop early or hold two elements |
| `-> Option<&'a mut Tree>` | `update(name, change: fn(mut Tree)) -> Bool` | Control flow inverts; `?` inside the callback returns from the callback |
| `Transaction<'c>` with `Drop` | `transaction(body: fn(mut Connection) -> Result)` | The same inversion; no guard outlives a statement |

### Stored closures that capture

Patterns 22, 34, and 35 are by design. A capturing lambda is a view of its
captured variables, so it cannot be returned or stored. A lambda with
`modifies` cannot list a variable whose type holds a view either. The
workaround is defunctionalization: a named cursor type whose fields are the
captured values, a sum type of handlers, and a `Matcher` record with a
method. Each closure becomes a type, and an open set of handlers becomes a
closed sum type that another package cannot extend.

### Graphs with cycles and self-reference

Patterns 29, 30, and 31 match idiomatic Rust. Safe Rust also uses indices
(`id-arena`, `petgraph`), spans, or interned symbols here, and a `&'a` arena
needs `typed-arena` and `RefCell`. Truss loses only the arena's pointer
identity and branded checks.

### Patterns that are clean in Truss and hard in Rust

| # | Pattern | Rust needs | Truss needs |
|---|---|---|---|
| 23 | Lending iterator | GATs, `type Item<'a> where Self: 'a` | Nothing; but see the soundness bug |
| 25 | Overlapping mutable windows | GATs | A positional loop over `mut` ranges |
| 26 | Conditional return of a `&mut` | Polonius, or a second lookup | Nothing |
| 33 | Sort by a borrowed key | A custom higher-ranked bound | `sort_by_key[view String]` |
| 37 | Threads that borrow locals | `Scope<'scope, 'env>` | `concurrent` |
| 38 | Async callback that borrows its argument | `for<'c> FnOnce(&'c mut C) -> BoxFuture<'c, R>` | A blocking callback |
| 39 | Indices checked once | An invariant brand lifetime and `unsafe` | A type invariant, proved |

## Soundness bugs

Both programs pass `truss check` and read freed memory when run. Both fall
under root causes that `truss-bugs/ownership/README.md` already describes,
and pull request #1838 holds a failing test for each.

| Program | Root cause in `truss-bugs/ownership/README.md` | Test in #1838 |
|---|---|---|
| `soundness/01-for-loop-keeps-a-lending-cursors-element` | 7, a cursor's element is modeled as a copy of the cursor's views | 7.2 and 7.3 |
| `soundness/02-generic-code-keeps-a-type-parameter-that-views-its-source` | 4, generic bodies treat a type parameter as never a view | "a generic function cannot grow a list while its callback's results on it are live" |

Root cause 4 lists the checks that a generic body skips: a returned view, a
store into a `mut` argument, and the `concurrent for` element check. The
second program reaches a fourth, the loan check: generic code mutates a `mut`
parameter while values derived from it are live.

### A `for` loop keeps a lending cursor's element

`soundness/01-for-loop-keeps-a-lending-cursors-element/run` iterates a cursor
whose `next(mut self)` returns a view of its own `buffer`, and keeps every
element in a list:

```
kept: [ke]
kept: [kept]
kept: [kept: [kept: [kept: [kept: [kept: [kept: [kept: [k]
```

The same loop written with `while mut upper.next_line() is Some(line)` is
rejected (`while-control`), because an explicit call follows the
returned-view rule: the element borrows the cursor. The `for` loop does not.
`stage0/ownership/ownership/actions.ml:928` gives the element
`list_copy_views builder cursor`, the views the cursor holds, instead of
the views that the result of `next(mut cursor)` holds. A use after free
follows: each kept element views a buffer that the next `next()` clears and
the end of the loop frees.

### Generic code keeps a type parameter that views its source

`soundness/02-generic-code-keeps-a-type-parameter-that-views-its-source/run`
calls a generic function that collects `key(item)` for each element and then
grows `items`:

```truss
fn keys_then_grow[Element: Copyable, Key](items: mut List[Element], key: fn(Element) -> Key) -> List[Key]
```

The caller instantiates `Key = view Person` with `fn(person) { person }`. Each
key is a pointer to an element, and the `push` reallocates the list:

| Program | Output |
|---|---|
| `run`, view keys and growth | `age 0 height 0`, twice |
| `no-growth-control`, view keys without growth | `age 36 height 170`, `age 85 height 160` |
| `owned-keys-control`, owned keys and growth | `ada 36 170`, `grace 85 160` |

In generic code a bare type parameter is never a view
(`stage0/type_checker/interface/properties.ml:444`), so the checker does not
treat `key(item)` as viewing `item`. Rust rejects the call instead:
`impl Fn(&E) -> K` means `for<'a> Fn(&'a E) -> K`, and `K` cannot name the
argument's lifetime. DESIGN.md already states the rule that would fix it:
"Generic code that stores a value requires `Storable`." Applied to a value
of an unbounded type parameter inside a generic body, the rule makes
`key(item)` view `item`, so the `push` is rejected unless `Key: Storable`.

## Not applicable

Truss has no stored references, raw pointers, trait objects, or `async`, so
these lifetime patterns have no counterpart:

| Rust pattern | Why it has no Truss counterpart |
|---|---|
| Variance, `'a: 'b`, the invariance of `&'a mut T` | No lifetime is ever compared to another. |
| `PhantomData<&'a T>` over a raw pointer | Truss code has no raw pointers. |
| Extending a lifetime with `unsafe` | Truss code has no `unsafe`. |
| `Pin` and self-referential futures | Truss has no `async`. |
| The default `'static` bound of `Box<dyn Trait>` | Truss has no trait objects. |

## Sources

- [The Rust Programming Language, Validating References with Lifetimes](https://doc.rust-lang.org/book/ch10-03-lifetime-syntax.html)
- [Rust by Example, explicit lifetime annotation](https://doc.rust-lang.org/rust-by-example/scope/lifetime/explicit.html)
- [The Rust Reference, lifetime elision](https://doc.rust-lang.org/reference/lifetime-elision.html)
- [The Rustonomicon, higher-rank trait bounds](https://doc.rust-lang.org/nomicon/hrtb.html)
- [pretzelhammer, Common Rust Lifetime Misconceptions](https://github.com/pretzelhammer/rust-blog/blob/master/posts/common-rust-lifetime-misconceptions.md)
- [Rust users forum, multiple lifetimes in structs](https://users.rust-lang.org/t/help-understanding-multiple-lifetimes-in-structs/82921)
- [Lifetime Kata, lifetimes on types](https://tfpk.github.io/lifetimekata/chapter_5.html)
- [Inside Rust, Polonius update (NLL problem case #3)](https://blog.rust-lang.org/inside-rust/2023/10/06/polonius-update/)
- [Rust users forum, return value borrowed in exclusive code paths](https://users.rust-lang.org/t/return-value-borrowed-even-in-exclusive-code-paths/55152)
- [lending-iterator crate](https://docs.rs/crate/lending-iterator/0.1.6/source/README.md) and [Rust internals, `windows_mut`](https://internals.rust-lang.org/t/a-windows-mut-method-on-slice/16941)
- [Learning Rust With Entirely Too Many Linked Lists, IterMut](https://cglab.ca/~abeinges/blah/too-many-lists/book/second-iter-mut.html)
- [typed-arena](https://github.com/SimonSapin/rust-typed-arena) and [Graphs and arena allocation](https://aminb.gitbooks.io/rust-for-c/content/graphs)
- [rustc-dev-guide, memory management (`'tcx`)](https://rustc-dev-guide.rust-lang.org/memory.html)
- [serde, understanding deserializer lifetimes](https://serde.rs/lifetimes.html)
- [syn `visit` module (`Visit<'ast>`)](https://docs.rs/syn/2.0.76/syn/visit/index.html)
- [ouroboros](https://docs.rs/crate/ouroboros/latest) and [self_cell](https://docs.rs/crate/self_cell/1.3.0/source/README.md)
- [Rust 2024 edition guide, RPIT lifetime capture](https://doc.rust-lang.org/edition-guide/rust-2024/rpit-lifetime-capture.html) and [RFC 3617, precise capturing](https://rust-lang.github.io/rfcs/3617-precise-capturing.html)
- [The Rust Reference, default trait object lifetime](https://doc.rust-lang.org/reference/lifetime-elision.html#default-trait-object-lifetimes)
- [`std::thread::scope`](https://doc.rust-lang.org/std/thread/fn.scope.html) and [RFC 3151, scoped threads](https://rust-lang.github.io/rfcs/3151-scoped-threads.html)
- [Rust users forum, async closure lifetimes](https://users.rust-lang.org/t/lifetime-with-generic-closure-parameter-returning-a-future/104345)
- [GhostCell](https://alastairreid.github.io/RelatedWork/papers/yanovski:unknown:2021) and [generativity](https://docs.rs/crate/generativity/1.2.1/source/README.md)
