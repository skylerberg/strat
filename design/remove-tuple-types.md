# Remove named tuple declarations

This proposal removes `tuple type` from Strat. It also removes the standard
library's nominal pairs and the compiler's dependency on the declaration of
`standard.map.Entry`. The baseline is commit `51e0f7a938`. The language and
library changes below need review before implementation.

## Decisions and compatibility

1. **Records bind by name.** A declaration such as `type Span(start: UInt64, end: UInt64)`
   defines a nominal type. Keep labels in any order, matching variable shorthand,
   the single-field exception, source evaluation order, visibility, proof
   fields, invariants, methods, updates and named patterns with `..`. Remove
   the modifier and its two-field minimum. A nominal span with an invariant
   should remain a record.
2. **Tuples bind by position.** Keep structural tuple types, expressions,
   nested patterns, lambda parameters and the existing arity rules. Keep
   both `let left, right = pair` and `let (left, right) = pair`. Parentheses
   alone cannot disambiguate a record pattern from a tuple pattern. The
   scrutinee still determines the interpretation. Leave numeric field
   access, rest patterns on tuples and tuple annotations on unparenthesized
   patterns subject to the existing rules.
3. **Map entries are ordered pairs.** Use `(Key, Value)` throughout both map
   APIs, including constructors, queries, models and iteration. A change
   from borrowed to owned iteration preserves the pattern and changes
   ownership. Use existing tuple inference for entries in map literals.
4. **Names carry no positional checks.** In `for value, key in names` over
   `Map[String, String]`, the binding named `value` receives the key. This
   formerly rejected program becomes valid. The same applies to swapped
   names in enumeration, zipped pairs and splits. Document this loss of
   checking. Require a migration audit of same-typed components. Do not
   infer intent from identifier spelling or reserve names in the library.

The third decision breaks callers that name `map.Entry`, including users of
sorted queries and LRU eviction. It removes a second representation of an
entry, per-iterator conversions and the need to synthesize record labels
for literals. Accept this API change explicitly. Preserve nominal user
records wherever names, distinct type identity or invariants matter.

| Existing use | Migration |
| --- | --- |
| `tuple type Span(start: UInt64, end: UInt64)` | `type Span(start: UInt64, end: UInt64)` |
| `Span(lo, hi)` | `Span(start: lo, end: hi)` |
| `let lo, hi = span` | `let (start: lo, end: hi) = span` |
| `core.Pair[A, B]`, `core.Indexed[T]`, `map.Entry[K, V]` | `(A, B)`, `(UInt64, T)`, `(K, V)` |
| `Some((first: left, second: right))` on a split | `Some((left, right))` |
| `table.map(fn(entry) { copy entry.key })` | `table.map(fn((key, _)) { copy key })` when a copy is required |
| `for key, value in table` | Keep the pattern. Audit uses of each binding. |

Review named patterns that compile after removing the modifier. In
`let (end, start) = span`, the record binds by name. In a tuple the first
component goes to `end`. Use explicit labels when changing a declaration
to a record. Document changes to generic instantiation, reflection, hashing
and serialized data wherever callers observe the nominal type. Do not
promise binary or wire compatibility from matching field order.

## Implementation order

Use one implementation worktree under `~/.worktrees/truss/`. Read
[Core](../strat/CORE.md) and [Core decisions](../strat/CORE_DECISIONS.md).
Implement one slice at a time. Keep the released compiler and its installed
library intact. Review correctness, simplification and test coverage
independently. Keep the coupled compiler and library changes in one PR.

### 1. Establish the constraints before deleting declarations

**Core approval.** Submit the proposed change to the frontend lead. The
current form can represent every surviving record as `Plain`. Removing the
modifier alone does not authorize a schema edit. Show the construction in
`type_checker/records.strat`, the two consumers in `root.strat` and
`patterns.strat`, and the absence of a remaining producer for `Tuple` as a
record kind. State the desired invariant that a record has exactly one
construction and binding discipline. Request only the removal described
in step 5. Obtain explicit approval before changing the frozen form or
`CORE_SYNTAX.md`. Continue independent work during review. If the lead
declines, retain the approved shape with `Plain` at construction and report
the remaining field. Do not encode the distinction elsewhere.

**Feasibility.** Exercise these cases first with focused tests in the
packages that own the behavior. Start with ordinary tuples under the
release. Run the actual changed library cases with the checkout compiler
as soon as the literal change is available.

- Borrow a tuple of noncopyable elements from an indexed list. Return a
  view of its second element. Destructure a mutable borrow, return the
  borrowed value and replace it without moving or mutating the key. Check
  `SortedMap.get_mut`, `get_or_insert`, `replace_value_at`, the mutable
  indexing method and `value_at` against their original signatures and
  contracts. Verify that a mutation updates the original slot.
- Prove preservation of the ordered keys across value replacement.
  Express component facts by destructuring in a block or a match.
  `pair.0` is rejected by the parser. Test quantified facts over a sequence
  of tuples and the view returned by `element`. Check the existing
  element-wise view normalization in `type_properties` against actual
  construction, binding and escape analysis.
- Check inferred and explicitly typed map literals, including a narrow
  integer key and an owned value. Verify the constructor's expected
  element type reaches both expressions.
- Check that a sorted range still borrows a contiguous slice in logarithmic
  time with zero allocations. Owned traversal must move each element once.
  Retain the existing list cursor and reversed list implementation.

If a case fails, isolate the smallest failing program. Fix a defect in
existing tuple support at the responsible pass. If a case requires new
language semantics, return the map representation decision for review
before proceeding with dependent edits. Preserve the original bounds,
proof strength, lifetimes and capabilities. Avoid projection intrinsics,
unchecked casts, copied ranges and parallel entry APIs.

### 2. Make consumers compile with either library

Stage 0 is the release with its library. Stage 1 is built by Stage 0 and
uses the checkout library. Both must compile the compiler sources. CI also
builds tools and the integration runner with Stage 0. Use positional patterns
that the release already accepts on its named pairs. Avoid introducing
a tuple type annotation on a value that still has a nominal type under
Stage 0. Preserve explicit ownership at the point of consumption.

- In `strat/prover/logic.strat`, remove `GroupMember` if the only operations
  remain construction and iteration. Store `List[(TriggerGroup, PendingSymbols)]`
  in `group_waiters` and push the pair directly. Preserve the proof that each
  pending count is positive. In
  `integration-tests/incremental/root.strat`, remove `Expectation` and
  return `(String, Bool)` from the match arms. Preserve the mismatch report.
- In `strat/kv/memory.strat`, use byte-list pairs for `Image.entries`,
  `to_image` and `sort_entries`. Construct each pair explicitly from the
  loop bindings. Keep duplicate-key rejection. Change `select_range` to
  compute a `core.Range[List[UInt8]]` and call `in_range` once in
  `scan_range`, so the library determines the slice type. Destructure
  `last()` positionally. Preserve empty tables, all bound combinations,
  the excluded-start successor, early stop and iteration order. Check
  persisted images separately from the compiler database format.
- In `strat/backend/c_objects/mach_o.strat`, destructure `at_or_before`
  inside `find_atom`, validate section and extent, then return a pair of
  views tied to `atoms`. Update all three callers. In
  `backend/optimization/slot_cells.strat`, migrate `at_or_before`, `after`,
  `filter` and `in_range` callbacks. Preserve offset arithmetic.
- Destructure enumerated items in parser `check` and `patterns`, syntax
  `root`, prover `encoding.make_tuple_constructors` and
  `tools/compiler-corpus/planetary_orbits.strat`. Check callback parameters
  as well as loop heads.
- Audit map transforms in `core/types`, `type_checker/integers`,
  `prover/call_edges`, `type_properties`, `backend/structural`, `compilation`,
  `pipeline` and `tools/strat-advisor`. Prefer an existing keys or values
  operation when its result type, order, cost and ownership agree.
- Migrate split results in `core/foreign`, `driver/root`, `declarations/names`,
  `support/diagnostic`, `packages/{manifest,project}`, `type_checker/resolve`,
  `foreign/{shared_libraries,c_compiler,adapters.tests}` and
  `pipeline/resolve.tests`. Check `strat-doctest`, `strat-advisor`,
  `strat-doc`, `strat-diff`, `strat-declarations` and the compiler corpus.
  Match `Some((left, right))` directly and discard unused parts with `_`.
- Review each remaining field selection by receiver type. Include
  `.index`, `.element`, `.first`, `.second`, `.key`, `.value`, labeled
  patterns, nested options, method chains, lambdas, contracts, fixtures
  and generated source. Remove unused imports and grants. Preserve
  unrelated records with the same field names.

### 3. Change map literal checking and the map library together

The current [literal checker](../strat/type_checker/sequences.strat)
requests the well-known `Entry` definition and passes two unlabeled
arguments to record construction. An ordinary two-field record would
reject literal expressions such as `[1: 2]`. The release also expects
that declaration when checking the checkout library. Build Stage 1 with
the installed library before running the changed library tests.

#### Literal inference and dependencies

1. Keep the specification path for `FiniteMapLiteral`, including
   `syntax.Entry` and `core.Entry`. Those nodes represent source and proof
   terms. Keep `Map` as the default runtime owner and select `SortedMap`
   from the expected type as today.
2. For a known target, derive the tuple context from its key and value
   arguments. For an inferred target, infer the first pair and use its
   component types to check subsequent pairs. Preserve conversions,
   generic constraints and diagnostic locations. Check each component
   against its expected type even when the expression can infer a
   different type. Keep the undetermined-type error for untyped `[:]`.
3. Share the tuple expression logic in `type_checker/root.strat` for
   contextual element inference and construction of `core.ExpressionKind.Tuple`.
   Preserve written origins for source tuples and desugared origins for
   synthesized pairs. Evaluate keys before values, once each, in source
   order. Remove synthetic unlabeled `syntax.Argument` lists, the
   `entry_id` lookup, record constructor inference and extraction of
   arguments from a nominal entry. Make the record `construct` helper
   private once its last external call disappears.
4. Typed empty literals call `empty`. Nonempty literals pass one owned
   `List[(Key, Value)]` to `from_entries`. Preserve constructor signature,
   list and owner dependencies, accessibility and proof obligations.
   Keep name resolution and invalidation in their current layers.
5. Remove `Item.Entry`, `Field.EntryKey` and `Field.EntryValue` from
   `standard_library/well_known.strat`, including enumeration, paths,
   synthesis, field owners, indices and names. Follow the deletion through
   dependency registration and generated fixtures. Keep `EntryCursor`,
   the map types and their still-used methods. Check for newly unused
   imports and helpers.

Compare the result with `sequences.literal`. Share existing list construction,
element validation and constructor calls where their semantics agree.
Preserve inference for variants, diverging expressions and numeric literals.
Avoid manufacturing syntax nodes or reusing a key's node ID for a pair.

#### One representation for entries

| Site | Result or parameter |
| --- | --- |
| `Map.element`, `SortedMap.element` | `view (Key, Value)` |
| `Map.map` | A callback with one tuple parameter, preserving effects and cost |
| `Map.remove_at`, `SortedMap.take_entry`, LRU eviction | An owned pair, inside the existing option where applicable |
| `EntryCursor.model`, `EntryCursor.next` | `Sequence[(Key, Value)]`, `Option[(Key, Value)]` |
| Both `from_entries` methods and sorted storage | `own List[(Key, Value)]` on input, one list in sorted storage |
| Sorted `first`, `last`, `before`, `after`, `at_or_before`, `at_or_after` | `Option[(view Key, view Value)]` borrowing the receiver |
| Sorted `pop_first`, `pop_last` | `Option[(Key, Value)]` |
| Sorted `in_range`, keys and values storage | `view List[(Key, Value)]` |
| Sorted `cursor`, `reversed` | `list.ListCursor[(Key, Value)]`, `list.Reversed[(Key, Value)]` |

In [map.strat](../standard/map.strat), delete the public `Entry` declaration.
Keep `StoredEntry` for the hash, chain link and stored fields. Destructure
the input once in `from_entries`, hash before moving the key, and retain
the storage capacity and linking proofs. Return the removed pair directly
from `remove_at`. Discard the key in `take`. Keep `EntryCursor` because it
consumes stored entries and omits table metadata. Do not copy keys or
values to satisfy a borrow.

- Convert `entry_pairs` and `entries_model` together. Keep one ordered
  sequence projection shared by the map model and cursor. Use tuple
  patterns in the functions passed to `to_map`. Preserve identity of each
  component, uniqueness, length, membership, lookup and size in
  `modeled_keys`. Audit rehashing, insertion, replacement and removal proofs.
- Rewrite `entry_values_sum`, both quantified measures in `Map.cursor`,
  `EntryCursor.next` and the cursor model equations. Preserve the connection
  to `values().model()`, the sum for every measure, the unconsumed suffix
  and exact progress. Retain `entry_keys` and `entry_values` where consumers
  depend on their separate projections.
- Prefer destructuring once per contract block. For repeated quantified
  access use a shared transparent proof projection only when it removes
  repeated logic. Keep it internal and domain-specific. Use `identical`
  for identity claims. Equality can collapse distinct representatives.

In [collections.strat](../standard/collections.strat), migrate `SortedMap`,
`SortedMapKeys`, `SortedMapValues` and `ordered_entries` together. Preserve
strict ordering, lower and upper bound lemmas, search indices, last-value
selection for duplicate keys in sorted construction, and the distinct-key
precondition on hash map construction. Keep the same ordering algorithm
and comparator on keys alone. Comparing whole tuples would impose a
constraint on `Value` and change duplicate handling.

Reuse `value_at` for mutable access when the caller has the required bounds
and its postconditions suffice. Destructure the borrowed slot once there.
Preserve key identity, callback count, `views` clauses and failure behavior
in `update`, indexing and replacement. Review `retain`, `take`, LRU
`insert` and removal for partial moves. Remove a private helper only when
its last distinct obligation has disappeared. Keep direct slices, list
cursors and reversed views. No new cursor or list conversion is needed.

Migrate `binary.write_map`, the map writer in `serialization`,
`FixedEnvironment.variables` and memory filesystem operations in `files`.
Preserve key-before-value output, iteration order and duplicate handling.
Check both generic reflection of a standalone pair and the dedicated map
encoding. A tuple reflects as `Tuple` and a nominal record as `Record`.
A tree encoder may change a standalone entry from an object to a list.

### 4. Remove the other nominal pairs

Delete `Indexed` and `Pair` from [core.strat](../standard/core.strat).
Keep `Enumerated` and `Zipped` as collection views with their existing
storage, lengths and iteration costs. Their elements change.

| Module | Work and obligations |
| --- | --- |
| `list` | Return `view (UInt64, Element)` from `Enumerated.element` and `view (Element, Other)` from `Zipped.element`. Change `Enumerated.map` and `Zipped.all` to one tuple parameter. Preserve indices, identity, short circuiting, effects and callback costs. |
| `list` | Return `(view List[Element], view List[Element])` from `split_at`. Preserve slice lengths and borrowing. |
| `list` sorting | Use `(Key, UInt64)` in keyed storage, `sort_keyed_pairs`, count and permutation lemmas, measures and order extraction. Preserve lexicographic tie breaking by original index, distinct in-range indices, one key call per item and allocation bounds. |
| `option` | Return `Option[(Value, Other)]` from consuming `zip`. Move both payloads on success. Check either missing input. |
| `text` | Return `Option[(UInt64, Character)]` from `CharactersWithOffsets.next`. Preserve byte offsets, UTF-8 boundaries and progress. Return pairs of string views from `split_at`, `split_once` and `split_once_last` with existing optionality. Preserve both model slices and boundary equivalences. |
| `unicode` | Flatten the private nested pair in `reorder` to `(UInt32, UInt64, UInt32)` for combining class, original position and encoded entry. Preserve lexicographic order and stable ties. Destructure the third component on writeback. |
| `der` | Return `(Value, UInt64)` inside the existing result. Destructure at recursive and outer reads. Preserve progress, trailing-input rejection and error offsets. |
| `compression` | Return two Huffman tables from `fixed_codes` and `dynamic_codes`. Return output and consumed offset from `inflate_from` and `gunzip_member`. Destructure success once. Retain progress, checksums, output bounds, trailer offsets and concatenated member handling. |

Keep unrelated domain records such as a zip view's two input lists.
Delete imports of `core` or `map` only when no remaining declaration
needs them. Review other standard library modules that consume splits,
offsets or iterators through inferred types.

### 5. Delete the declaration feature across the frontend

Paths in this section are relative to `strat/` unless stated otherwise.

**Lexing and parsing**

- In `lexer/root.strat`, remove the `tuple` lookahead for a following
  `type` and the `internal` recovery starter. Keep normal identifier
  lexing. In `parser/atoms.strat`, remove `ContextualKeyword.Tuple` and
  both spelling mappings. Remove it from `begins_after_internal`.
- In `parser/definitions.strat`, remove the modifier branch, optional
  span, validity test and `MisplacedTuple` report. Parse fields directly.
  Collapse the extra arguments at every caller. Remove the special
  unexpected-name branch before `type`. Simplify `report_unexpected_name`
  for its remaining `const` and `static` use. Preserve recovery at the next
  definition. Ensure an old declaration always produces a diagnostic,
  even if recovery parses the following record.
- Keep tuple expressions, types, statement patterns, parenthesized
  patterns and the capitalized `Tuple` reflection arm. Leave the
  `type` contextual keyword and foreign type parsing intact.

**Syntax, Core and persistence**

- In `syntax/root.strat`, reduce `TypeBody.Fields` to its field list.
  Express the remaining invariant directly as nonempty variants when
  the body is `Variants`. Drop vacuous cases. In `syntax/printer.strat`,
  emit the ordinary type prefix. Simplify patterns that used `..` only
  to skip the flag.
- With approval, delete `RecordKind` in `core/root.strat` and use
  `Shape.Record(fields: List[Field])`. Update the matching production in
  `CORE_SYNTAX.md`. Keep `Shape.Sum`, `Shape.Refinement`, structural
  `Type.Tuple`, tuple expressions and tuple patterns unchanged.
- In `type_checker/records.strat`, remove kind computation in declaration
  checking and kind forwarding in field completion. Simplify destructuring
  and construction at both sites. Remove vacuous record rest patterns
  across consumers. Update fixtures in `type_properties`, `backend/shapes`,
  `backend/structural`, `prover/{occurrences,encoding}` and `compilation`.
- Bump `database/tables.strat`'s format version once for the combined
  incompatible persisted changes. Use the next free version at merge
  time, currently 101. Include changes to encoded syntax, diagnostic
  discriminants and well-known items in the audit even if Core stays
  frozen. Verify the existing version mismatch path rejects or rebuilds
  stale data before decoding rows. Keep normal incremental reuse within
  the new version. Do not add an old-schema reader.

**Construction and patterns**

- In `type_checker/root.strat`, let `construct` select only the optional
  variant tag. Remove the tuple branch, kind, position and precondition
  from `field_index`. Iterate over arguments directly. Remove the
  position guard used only for positional indexing. Retain field count,
  missing, unknown and repeated field diagnostics, shorthand lookup,
  ownership, proof phase, generic inference, view conversion and
  evaluation order. Keep field indices for the selected declarations.
- In `type_checker/patterns.strat`, delete `bind_tuple_record` and both
  dispatch paths into it. Delete the temporary list built from record
  fields, positional field lookup, named-field order scan and its
  diagnostic payload. Preserve the distinction between bare tuple
  patterns and parenthesized fields. Share tuple arity and child binding
  logic where possible without allocating a converted pattern tree.
  Reject labels and rest on a tuple as before. Preserve refinement
  unwrapping in the existing path. Check diagnostic precedence for
  opaque or inaccessible records explicitly.
- Retain named record and variant matching, singleton shorthand, rest,
  visibility, repeated and omitted fields, substitutions and proof
  erasure. Consolidate duplicate field lookup for a labeled pattern
  and a same-name binding if both still report the correct source node.
  Leave coverage checking and MIR lowering on existing Core forms.

**Diagnostics and tools**

- Delete `ParserCode.MisplacedTuple` and `TypesCode.OutOfOrder` from
  `support/diagnostic.strat`, including both serialization directions.
  Remove `TuplePatternOutOfOrder` and the nominal `TuplePatternArity`
  from `type_checker/inference_diagnostics.strat`. Rename
  `AnonymousTuplePatternArity` to `TuplePatternArity`. Retain element
  counts, the non-tuple error and the suggestion to bind records by
  name. Keep the public `types.not_a_tuple_type` code. Drop `is_field`
  from `ArgumentLabelMismatch`, its caller and renderer. Keep function
  and method label diagnostics. Preserve unrelated ordering diagnostics.
- In `tools/strat-format/layout.strat`, remove the conditional prefix
  and its spacing logic. In `tools/strat-diff/declarations.strat`,
  simplify the empty opaque body. Remove the opaque modifier comparison
  test while retaining coverage for private field changes. Remove the
  lowercase keyword from `site/strat.xml`.
- Revise GUIDE sections 3 and 6, the pattern table, map examples and
  every affected code block. Explain borrowed and owned iteration,
  positional binding, named shorthand and migration of same-typed
  fields. Check the reflection and serialization examples against the
  new APIs. Keep valid uses of the term “tuple type” for structural types.

## Regression coverage and retired claims

Name the decision from the first section and the exact old and new claims
in the implementation PR. Keep one claim per test. Preserve tests whose
names predate anonymous tuples. Use focused assertions on behavior, typed
diagnostic codes and source positions. Reuse existing coverage before
adding a new test.

### Claims to retire or replace

| Decision | Existing claim | Disposition |
| --- | --- | --- |
| Records bind by name | The modifier parses on private and public records and requires two fields. | Replace parser acceptance and minimum-arity tests with rejection at the obsolete modifier. Check recovery of a following definition. Remove the lexer starter case. |
| Records bind by name | Only `tuple` may precede `type`. | Remove the special typo diagnostic. Keep ordinary recovery for `tupel type` and `record type`. Keep the theorem named `type` and rename its test. Check `tuple` as an identifier. |
| Records bind by name | A named tuple accepts positional and mixed labeled arguments, rejects out-of-order labels and reports missing positional fields. | Retire those three constructor claims in `inference/tuples`. Verify ordinary records reject unlabeled expressions and accept reordered labels with source-order evaluation. Keep function label tests. |
| Records bind by name | A tuple record permits explicit named matching and positional patterns, including a proof field. | Retire the hybrid claim. Preserve explicit named matching and proof-field erasure on records. Keep the enumeration part of `tuple_pattern_binds_tuple_type_fields_by_position` if no other test covers it. |
| Tuples bind by position | A positional pattern on a named generic pair binds instantiated fields. | Preserve generic substitution through a named record pattern in `type_checker/functions.tests.strat`. Remove the redundant nominal pattern assertion in `root.tests.strat`. Retain the existing structural tuple and generic tuple argument tests. |
| Names carry no positional checks | Swapping bare names in `let (high, low)` or `for value, key` reports `types.out_of_order`. | Retire both error files. Check the exact runtime result of a same-typed tuple and a one-entry map with distinct values. Remove only the second swapped-field diagnostic row in `strat/REGRESSIONS.md`. |
| Map entries are ordered pairs | Runtime literals construct the fields of the well-known entry record. | Preserve the archived constructor test. Assert a tuple in the sequence literal with the expected key and value types. Check the selected constructor and the empty path separately. |

Retire these three files under `integration-tests/known-defects/` because
their premises require the removed declaration. Record the dispositions
as retired claims in the PR.

- `parser/parser.unexpected_token-a_tuple_type_whose_second_field_does_not_parse_reports_only_that_field.strat`
  assumes the modifier is valid. Keep malformed second-field recovery
  coverage on an ordinary record.
- `prover/refinements/a_refined_tuple_type_destructures_by_position_and_keeps_its_invariant.strat`
  requires positional access to a nominal carrier. Preserve the invariant
  claim using named destructuring of a refined record. If the surviving
  claim exposes a defect, record that defect under the existing policy.
- `inference/types.out_of_order-a_variable_named_like_another_field_of_a_tuple_type_is_an_error.strat`
  requires a field-name check on positional bindings. The same-typed
  runtime test specifies the replacement.

### Fixtures and behavior to preserve

- In `integration-tests/inference/tuples`, preserve the previous-binding
  initializer test with a tuple swap. Keep wrong arity on a map loop,
  tuple length mismatch, positional patterns on ordinary records and
  the nine-element hash bound. Rename the existing parenthesized map
  loop test and the lambda test in `inference/patterns` to describe their
  actual inputs. Keep the first matching alternative in the codegen
  or-pattern test observable. Keep tests of early exit and temporary
  lifetimes.
- In `strat/backend/ssa/{members,switch_forms,switches}.tests.strat`
  and `backend/optimization/threading.tests.strat`, migrate `Written` and
  `Computed`. Keep records when fields distinguish same-typed bounds or
  targets. Use tuples for positional data with no named consumers.
  Preserve the optimization assertions. In `pipeline/resolve.tests.strat`,
  delete `ExpectedMessage` and its one-element loop. Pass the only input
  directly to the existing diagnostic check.
- Migrate map stubs in `pipeline/{frontend_database,whole_programs}.tests.strat`
  and their clients in `lowering.tests.strat` and
  `plain_parameters.tests.strat`. Remove obsolete entry declarations,
  constructors and field projections from embedded source. Update
  `type_checker/loops.tests.strat` to check the actual element views,
  including the callback. Check both the pattern and the iterator value
  as tuples of two viewed parameters. Retain formatter tests for
  structural tuples.
- Exercise inferred, contextual, empty and nonempty map literals, both
  owners, an incompatible later component with its source position,
  a variant payload, evaluation order with side effects and a proof
  finite map. Check duplicate keys according to each constructor's
  contract. Cover a comparable key paired with a noncomparable value.
- Check borrowed and owned map loops, ordered and reversed sorted
  traversal, ranges at both endpoints, mutation through a returned
  borrow, eviction and early termination with owned elements. Check
  a borrowed element cannot escape a temporary. Use small distinct
  inputs that reveal swaps. Keep dedicated map serialization tests and
  check round trips for the memory store, including malformed images.
- Preserve tuple ordering and map-key behavior in `core.tests.strat`,
  stable sorting with equal keys, enumeration indices, zip short
  circuiting, moved option payloads, split endpoints, UTF-8 byte offsets
  and view provenance. Check the changed proof contracts in CI. Preserve
  actual parser, binary, compression and Unicode behavior independently
  of representation.
- Extend the incremental suite with an edit to a map constructor
  dependency if existing scenarios do not exercise it. Change the expected map key type in an imported
  application declaration so a literal crosses an integer bound. Compare
  cached and clean reports in the runner's usual directions. Assert
  exact dependency rows or recomputation in database or pipeline tests.
  Exercise edits to the actual `from_entries` signature in a pipeline
  database fixture with a stub library. Keep the archived-standard test
  independent of source availability.

## Verification and delivery

Start each command at the worktree root. Derive the package list from
the actual diff and each enclosing `strat.toml`. Use the installed
release for changed compiler packages and tools. A test of the checker
can run under the release while exercising the new checker on a string.
Use the checkout compiler for consumers that require the new library.
On macOS first set the compiler and SDK as described in AGENTS.md.

1. Run `strat test -C <package>` once per edited compiler package and
   tool. Include the lexer, standard library metadata, nested backend
   packages, pipeline and all migrated consumers. Check changed standalone
   compiler corpus programs individually with the appropriate compiler.
   The Tools workflow selects `tools/strat-*` and has separate handling
   for Wasm. It does not cover every corpus program.
2. Build the checkout toolchain following the [README](../README.md).
   Keep the release on PATH. Rebuild after compiler changes. Run only
   tests of changed standard modules with this toolchain. Adjust the
   file list to match the final diff. Add a focused test for DER through
   its existing caller or a new module test if required.

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain --name strat strat/driver
_build/toolchain/bin/strat test -C standard --skip-proofs \
  core.tests.strat list.tests.strat option.tests.strat text.tests.strat \
  map.tests.strat collections.tests.strat unicode.tests.strat \
  compression.tests.strat binary.tests.strat serialization.tests.strat \
  environment.tests.strat files.tests.strat
```

3. For changed GUIDE blocks run all root and site doctests. Use the
   checkout toolchain because examples depend on the new library.
   Point the incremental suite at the checkout executable.

```sh
_build/toolchain/bin/strat run -C tools/strat-doctest -- *.md site/*.md
_build/toolchain/bin/strat test -C _build/doctest
STRAT_COMPILER="$PWD/_build/toolchain/bin/strat" strat test --skip-proofs -C integration-tests/incremental
```

4. Follow the CI runner setup with the binary beside the checkout
   toolchain. Pass only touched directories or files. Add the precise
   paths of new and renamed tests to the selection.

```sh
strat build --dev --skip-proofs -C integration-tests/runner \
  -o "$PWD/_build/toolchain/bin/integration-tests-runner"
_build/toolchain/bin/integration-tests-runner \
  integration-tests/inference/tuples \
  integration-tests/inference/patterns \
  integration-tests/patterns \
  integration-tests/codegen/runs/an_or_pattern_takes_the_bindings_of_its_first_matching_alternative.strat
```

5. Review the diff for obsolete imports, test-only grants, unreachable
   branches, redundant visibility, dead proof helpers and duplicate
   projections. Search tracked paths as well as contents. Classify hits
   for `tuple type`, `RecordKind`, `is_tuple`, `MisplacedTuple`,
   `misplaced_tuple`, `types.out_of_order`, `TuplePatternOutOfOrder`,
   `bind_tuple_record`, `AnonymousTuplePatternArity`, `core.Indexed`,
   `core.Pair`, `map.Entry`, `Item.Entry`, `EntryKey` and `EntryValue`.
   Keep unrelated cursor, tuple, syntax and proof concepts. Check
   negative fixtures and historical prose manually. Inspect the final
   diff for weakened postconditions, added capabilities and hidden copies.
6. Push and open the implementation PR as soon as the work is ready,
   including when local tests are still running. List the accepted
   decisions, retired claims, Core review outcome and verification status.
   Leave the full standard proofs, self-hosted compiler build and proofs,
   full integrations, tool matrix and document suite to CI. Fix failures
   and push again. Wait for explicit merge instructions and passing CI.
   After merging, delete the remote branch, worktree and local branch,
   then update the main checkout.

The change is complete when the release builds the compiler, the checkout
compiler checks its own sources with the new library, both map families
use the same pair representation, and the surviving language, ownership,
proof, cost and incremental claims pass. Remove this implementation plan
once the durable decisions and migration guidance are in the GUIDE and
the approved Core documentation.
