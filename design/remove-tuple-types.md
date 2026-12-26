# Remove named tuple declarations

Keep two product forms. Use records for named fields and tuples for ordered
components. Remove `tuple type`, `core.Pair`, `core.Indexed` and `map.Entry`.
The compiler should know how to check a tuple and call a collection
constructor. It should have no knowledge of a map entry declaration.

| Delete | Reuse |
| --- | --- |
| The declaration modifier, record kind and positional record checker | Ordinary record construction and binding |
| Synthetic entry constructors, field metadata and dependencies | Tuple expressions, list literals and `from_entries` |
| Nominal pairs in iterators, queries and sorted storage | Tuple patterns, list views, cursors and slices |
| Private helpers that return an unused key or repeat list operations | `SortedMap.take`, `value_at` and existing list methods |
| Fixtures that only group positional arguments | Tuple literals or direct arguments |

Keep a helper when it owns a distinct operation or proof obligation.
Add a shared function only when it replaces concrete duplicated logic.
Keep one implementation of each operation through the migration. Make
the compiler and library changes in one PR without a transition release.

## Decisions and compatibility

Confirm these breaking changes before implementation.

1. **Records bind by name.** Keep label reordering, matching variable
   shorthand, single-field construction, source evaluation order, proof
   fields, visibility, invariants, updates and named patterns with `..`.
   Preserve nominal identity when it carries meaning.
2. **Tuples bind by position.** Keep both `let left, right = pair` and
   `let (left, right) = pair`. The scrutinee disambiguates parenthesized
   patterns. Keep existing arity, annotation, rest and projection rules.
3. **Map entries are ordered pairs.** Use `(Key, Value)` throughout both
   map families. Borrowed and owned iteration use the same patterns.
   This also changes sorted queries, range slices, LRU eviction and
   direct calls to `from_entries`.
4. **Names carry no positional checks.** In `for value, key in names`
   over `Map[String, String]`, the binding named `value` receives the key.
   This formerly rejected program becomes valid. Audit same-typed
   components in maps, enumeration, zip and splits. Document the lost
   check. Do not recreate it through identifier spelling.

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
independently. Refresh the inventory against the implementation base.

### 1. Establish the constraints before deleting declarations

**Core approval.** Ask the frontend lead to review the minimal change in
step 5. Show the producer in `type_checker/records.strat` and consumers
in `root.strat` and `patterns.strat`. Once records have one binding
discipline, no declaration produces `RecordKind.Tuple`. The frozen form
can still represent every record as `Plain`. Obtain explicit approval
before changing the form or `CORE_SYNTAX.md`. Continue independent work
during review. If declined, construct `Plain` and report the retained
field. Do not encode the distinction elsewhere.

**Prove the risky operations first.** Work on the actual consumers.
Use existing tests and contracts as the baseline. Capture the current
result and solver work for the same small obligations before changing
them. Use focused pipeline or prover tests under the release for tuple
behavior. Leave whole-library proof measurements to CI.

| First change | Evidence required before broad migration |
| --- | --- |
| Borrow the second component of an indexed pair in `SortedMap.value_at` | A noncopyable key stays in place. A write through the returned borrow updates the original value. A view cannot outlive its source. |
| Destructure tuple entries in `entries_strictly_ascending` and the retained-prefix invariant of `SortedMap.retain` | The doubly quantified ordering facts still prove. Compare solver outcomes and times on the same inputs. Investigate new timeouts or material regressions. |
| Check `[1: 2]` with the archived `from_entries` signature | The selected method receives one list of tuples. Context reaches a narrow key and both components retain their source locations. Also check an inferred literal and an owned payload. |
| Return a borrowed range and consume a sorted map | The range remains a contiguous slice with logarithmic search and zero allocations. The existing list cursor moves each element once. |

Keep these checks in the packages that own the behavior. Do not add a
second test suite or assert elapsed time in tests. Run the changed library
with the checkout compiler once step 3 is available. If a check fails,
isolate the smallest program. Fix existing tuple support in the responsible
pass. Reopen the representation decision if new semantics are needed.
Preserve costs, lifetimes, proof strength and capabilities. No projection
intrinsic, cast, copied range or compatibility wrapper is part of the plan.

### 2. Make consumers compile with either library

Stage 0 is the release with its library. Stage 1 is built by Stage 0 and
uses the checkout library. Both must compile the compiler sources. CI also
builds tools and the integration runner with Stage 0. Use positional patterns
that the release already accepts on its named pairs. Avoid introducing
a tuple type annotation on a value that still has a nominal type under
Stage 0. Preserve explicit ownership at the point of consumption.

- In `strat/prover/logic.strat`, delete `GroupMember`. Store
  `List[(TriggerGroup, PendingSymbols)]`
  in `group_waiters` and push the pair directly. Preserve the proof that each
  pending count is positive.
- In `integration-tests/incremental/root.strat`, remove `Expectation` and
  return `(String, Bool)` from the match arms. Preserve the mismatch report.
- In `strat/kv/memory.strat`, use byte-list pairs for `Image.entries`,
  `to_image` and `sort_entries`. Construct each pair explicitly from the
  loop bindings. Keep the loop in `sort_entries` and its call to
  `replace`. A previous value means the image repeats a key. Reject it
  as corrupt. Both `insert` and sorted bulk construction discard the
  evidence needed for that check. Change `select_range` to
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
  Bind `(left, right)` directly for list and string `split_at`. Match
  `Some((left, right))` for `split_once` and `split_once_last`. Discard
  unused components with `_` and preserve the absent case.
- Review each remaining field selection by receiver type. Include
  `.index`, `.element`, `.first`, `.second`, `.key`, `.value`, labeled
  patterns, nested options, method chains, lambdas, contracts, fixtures
  and generated source. Remove unused imports and grants. Preserve
  unrelated records with the same field names.

### 3. Change map literal checking and the map library together

The release constructs `Entry` with two unlabeled arguments for `[1: 2]`.
An ordinary record would reject those arguments. Land the new checker
and both `from_entries` signatures together. Build Stage 1 with the
installed library before running the changed library tests.

#### Delete the nominal entry path from literal checking

Keep the parsed `syntax.Entry` with its two source nodes. Keep the
`FiniteMapLiteral` branch and `core.Entry` for proof terms. The remaining
runtime work in [sequences.map_literal](../strat/type_checker/sequences.strat)
is selecting the owner and passing a list of pairs to its constructor.

1. Use the expected `SortedMap` or default to `Map`. Dispatch a typed
   empty literal directly to `construct_empty`. Preserve `TypesUndetermined`
   for an untyped `[:]`. Empty literals need no entry, list or
   `from_entries` dependency.
2. For a known target use its key and value arguments as the tuple
   context. Otherwise infer the first pair once and use its component
   types for the target and subsequent entries. Keep one traversal.
   Evaluate key then value in source order. Preserve integer narrowing,
   variant inference, diverging expressions and ownership conversions.
3. Use `infer_owned` for runtime components and check their types at the
   original expressions. Share the construction of a typed Core tuple
   with the `Tuple` arm in [root.strat](../strat/type_checker/root.strat).
   Pass already checked elements and an origin. A written tuple keeps
   its origin. A synthesized pair gets a fresh Core node and a desugared
   origin. Do not build temporary syntax, clone expressions, borrow a
   key's node ID or infer a component twice.
4. Reuse `list_type`, `constructor` and the local `sequences.construct`
   for the owned list and `from_entries` call. Keep the existing input
   and result checks. Share the final sequence construction with
   `sequences.literal` if it is identical. Keep array, viewed-list and
   proof cases out of the map path. Avoid a generic literal framework.
5. Delete the `entry_id` requirement, synthetic arguments, record
   inference and extraction of nominal type arguments. Make the separate
   record helper `type_checker.construct` private. Retain dependencies
   on the actual target, types and selected method. Preserve name
   resolution, accessibility and invalidation at their existing layers.
6. Remove `Item.Entry`, `Field.EntryKey` and `Field.EntryValue` from
   `standard_library/well_known.strat`, including enumeration, paths,
   synthesis, owners, indices and names. Remove any now-unused imports,
   registration and fixtures. Keep `EntryCursor` and its protocol.

#### One representation for entries

| Site | Result or parameter |
| --- | --- |
| `Map.element`, `SortedMap.element` | `view (Key, Value)` |
| `Map.map` | A callback with one tuple parameter, preserving effects and cost |
| `Map.remove_at`, LRU eviction | An owned pair, inside the existing option where applicable |
| `EntryCursor.model`, `EntryCursor.next` | `Sequence[(Key, Value)]`, `Option[(Key, Value)]` |
| Both `from_entries` methods and sorted storage | `own List[(Key, Value)]` on input, one list in sorted storage |
| Sorted `first`, `last`, `before`, `after`, `at_or_before`, `at_or_after` | `Option[(view Key, view Value)]` borrowing the receiver |
| Sorted `pop_first`, `pop_last` | `Option[(Key, Value)]` |
| Sorted `in_range`, keys and values storage | `view List[(Key, Value)]` |
| Sorted `cursor`, `reversed` | `list.ListCursor[(Key, Value)]`, `list.Reversed[(Key, Value)]` |

#### Hash maps and proofs

Delete the public `Entry` declaration in [map.strat](../standard/map.strat).
Keep `StoredEntry` because it also stores the hash and chain link. Keep
`EntryCursor` because it consumes those entries and yields only the pair.
Destructure once in `from_entries`, hash before moving the key, and
preserve capacity and linking proofs. Let `remove_at` return the pair
needed for LRU eviction. Discard the key in `Map.take`.

- Convert `entry_pairs` and `entries_model` in place. Keep one ordered
  projection shared by the map model and cursor. Both map families use
  `entries_model` and `Sequence.to_map`. Destructure in its two callbacks.
  Retain `entry_keys` and `entry_values` for the set, hashing and value
  models. Preserve length, identity, uniqueness, lookup and size through
  insertion, rehashing, replacement and removal.
- In `Map.cursor` and `EntryCursor.next`, preserve exact remaining length,
  head identity, the unconsumed suffix, agreement with `values().model()`
  and the sum for every measure. Use `identical` for identity claims.
- `stored_entry_values_sum` and `entry_values_sum` both remove the last
  element to prove equal sums. Replace both inductions with one private
  theorem over two equal-length sequences whose measures agree at each
  index. The existing `sum_of_equal_measures` covers one sequence.
  Discharge the pointwise premise at the cursor and removal sites from
  the existing projection contracts. Keep this reduction only if it
  deletes both recursions without adding adapters or weakening proofs.

#### Sorted maps

Use a single list of pairs in [collections.strat](../standard/collections.strat).
Borrow it for keys, values and ranges. Return its existing cursor and
reversed view. Preserve last-value selection in `ordered_entries` and the
distinct-key precondition of hash map construction. Sort by key alone.
Comparing whole tuples would constrain `Value` and change duplicate handling.

- Move the body of private `take_entry` into `take`. Destructure the
  removed pair once and return its value. Have `remove` discard the
  result of `take`. Neither caller needs the removed key. Delete
  `take_entry` and the option-remapping match. Preserve the search,
  ordering lemmas, absence proof and `views in self`.
- Use `entries.first()` and `entries.last()` directly. Use
  `entries.get(position)` after `index_at_or_after` or `index_after`
  for successor queries. Keep the positive-index check before subtracting
  one in predecessor queries. Keep `pop_last` on `try_pop` and keep
  `in_range` as a slice. Verify the list view types and postconditions
  discharge each existing public contract.
- Destructure the mutable slot in `value_at`. Route `get_mut`,
  `get_or_insert`, `at_mut` and `update` through it when their bounds
  and borrow contracts suffice. Preserve the exact key identities in
  `replace_value_at` and the single callback invocation in `update`.
  Preserve the precise place when a proof needs it. Avoid a second
  accessor or fresh lookup.
- Destructure once in a contract block or match. Use a shared internal
  transparent proof function only for a repeated projection that cannot
  be expressed clearly at its use sites. Keep quantifier triggers
  effective. Preserve the strict-order, search, range and retention
  invariants. Strat rejects `pair.0`.

Migrate `binary.write_map`, the map writer in `serialization`,
`FixedEnvironment.variables` and memory filesystem operations in `files`.
Preserve key-before-value output and iteration order. Check standalone
pairs separately from dedicated map encoding. Generic reflection sees
`Tuple` instead of `Record`, so an entry may serialize as a list.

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
  both spelling mappings.
- In `parser/definitions.strat`, remove `Tuple` from `begins_after_internal`.
  Delete the modifier branch, optional span, validity test and
  `MisplacedTuple` report. Parse fields directly.
  Collapse the extra arguments at every caller. Remove the special
  unexpected-name branch before `type`. Inline `report_unexpected_name`
  at its only remaining call for `const` and `static`. Pass the reserved
  word code and suggestion directly to `report_quoting`. Keep the quoted
  span and token consumption. Recover at the next definition. Diagnose the
  obsolete modifier even when recovery parses the following record.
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
  time. Include changes to encoded syntax, diagnostic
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
  patterns and parenthesized fields. Reuse recursive `bind` and the same
  arity diagnostic. Keep the two small syntax traversals if merging
  them would require a temporary list, an adapter or a mode flag.
  Reject labels and rest on a tuple as before. Preserve refinement
  unwrapping in the existing path. Check diagnostic precedence for
  opaque or inaccessible records explicitly.
- Retain named record and variant matching, singleton shorthand, rest,
  visibility, repeated and omitted fields, substitutions and proof
  erasure. Resolve the name and child for labeled fields and shorthand,
  then use one lookup and one unknown-field diagnostic at the name.
  Handle rest and the single-field exception before lookup.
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
  tuple length mismatch, rejection of bare positional patterns on records and
  the nine-element hash bound. Rename the existing parenthesized map
  loop test and the lambda test in `inference/patterns` to describe their
  actual inputs. Keep the first matching alternative in the codegen
  or-pattern test observable. Keep tests of early exit and temporary
  lifetimes.
- Delete the three `Written` declarations in `strat/backend/ssa`.
  Use pairs in `members.tests.strat` and triples in `switch_forms.tests.strat`
  and `switches.tests.strat`. Retain the existing range validation,
  dispatch and result assertions. In `backend/optimization/threading.tests.strat`,
  replace the `Computed` constructor and its immediate destructuring
  with a tuple parameter to `join_computed`. In `pipeline/resolve.tests.strat`,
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
  check memory store round trips. In a separate test, load an otherwise
  valid image with a correct checksum and two entries for one key.
  Expect corruption from duplicate detection. A damaged checksum would
  exercise the wrong path.
- Preserve tuple ordering and map-key behavior in `core.tests.strat`,
  stable sorting with equal keys, enumeration indices, zip short
  circuiting, moved option payloads, split endpoints, UTF-8 byte offsets
  and view provenance. Check the changed proof contracts in CI. Preserve
  actual parser, binary, compression and Unicode behavior independently
  of representation.
- Exercise a change to the `from_entries` signature in the pipeline
  database fixture with an archived stub library. Check invalidation
  for nonempty literals and independence of the empty path. If existing
  incremental scenarios miss the dependency, edit an imported map key
  type so a literal crosses an integer bound. Let the incremental runner
  compare cached and clean reports in both directions.

## Verification and delivery

Work from the implementation worktree root. On macOS set the compiler
and SDK as described in AGENTS.md.

1. With the release on PATH, run `strat test -C <package>` for each
   edited compiler package and tool. Derive packages from the diff and
   enclosing manifests, including nested backend packages. Check changed
   standalone compiler corpus programs individually.
2. Build Stage 1 following the [README](../README.md). Check the compiler
   against the checkout library. Adjust module tests to the final diff.
   Include `x509.tests.strat` for its existing call to `der.parse`.

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain --name strat strat/driver
_build/toolchain/bin/strat check --skip-proofs -C strat/driver
_build/toolchain/bin/strat test -C standard --skip-proofs \
  core.tests.strat list.tests.strat option.tests.strat text.tests.strat \
  map.tests.strat collections.tests.strat unicode.tests.strat \
  compression.tests.strat binary.tests.strat serialization.tests.strat \
  environment.tests.strat files.tests.strat x509.tests.strat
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
   projections. Check for obsolete paths after each replacement.
   In particular, look for a second entry type, a second mutable slot
   accessor, a second tuple checker or a third sum induction. Search
   tracked paths as well as contents. Classify hits
   for `tuple type`, `RecordKind`, `is_tuple`, `MisplacedTuple`,
   `misplaced_tuple`, `types.out_of_order`, `TuplePatternOutOfOrder`,
   `bind_tuple_record`, `AnonymousTuplePatternArity`, `core.Indexed`,
   `core.Pair`, `map.Entry`, `Item.Entry`, `EntryKey` and `EntryValue`.
   Keep unrelated cursor, tuple, syntax and proof concepts. Check
   negative fixtures and historical prose manually. Inspect the final
   diff for weakened postconditions, added capabilities and hidden copies.
6. Push and open the implementation PR when ready, even if local tests
   are running. Report the decisions, retired claims, Core review and
   verification status. Leave full proofs, the Stage 2 build, full
   integrations and the tools matrix to CI. Fix failures and push again.
   Follow AGENTS.md for merge approval and cleanup.

Remove this plan when the GUIDE and approved Core documentation capture
the lasting decisions and the implementation passes CI.
