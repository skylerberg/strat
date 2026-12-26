# Restrict record updates to direct fields

## Proposed language decision

A `with` expression constructs a value from a base and replacements for
its direct fields. Each replacement names one field. Retire dotted
labels such as `point.x:`. Keep member expressions in the base and in
replacement values. Keep nested `with` expressions.

```text
mark with (size: 3)
mark with (point: mark.point with (x: 4), size)
(own signature) with (own effects, count: 0)
```

This change breaks source compatibility. A search of tracked Strat
sources at `8990293233` found dotted labels only in tests. The
[prover](prover/core.strat) already uses explicit nesting. External
packages may use dotted labels.

Flat updates let a program replace related fields together. For a record
with invariant `low <= high`, changing both bounds from `[0, 10]` to
`[20, 30]` illustrates why the distinction matters.

```text
interval with (low: 20, high: 30)
```

The combined result satisfies the invariant. Assigning `low = 20` first
would violate it. The [guide](../GUIDE.md#type-invariants) guarantees
this distinction. Dotted labels extend the obligation to intermediate
records. They also require rules for overlapping paths, access through
views and potential at each projection. Explicit construction gives each
record its own invariant check using the existing language rules.

## Semantics to preserve

1. Evaluate the base once. Preserve the rules for plain values, copies,
   moves, views and the rejection of a `mut` base.
2. Resolve each explicit label against the direct fields of the record
   or the selected variant. Resolve a shorthand variable in the value
   namespace and use its name as the label. Preserve mode-qualified
   shorthand such as `own effects`.
3. Reject a second replacement for the same field at the second name.
   Require a label or shorthand even for single-field records.
   `UserId(7)` remains valid. `id with (7)` remains invalid.
4. Evaluate runtime replacements once in source order. Each expression
   has the original lexical bindings. No replacement observes a partially
   updated result. Preserve the phase and erasure of proof fields.
5. Inherit omitted fields from the base. Check the record invariant on
   the combined result. Preserve the result type, refinement obligations,
   ownership, view lifetimes and amortized cost obligations.
6. Reject a dotted label during parsing. A dotted value such as
   `mark with (size: other.size)` remains valid. An unlabeled
   `other.size` remains an expression subject to the usual missing
   label diagnostic.

### Separate decision on empty updates

Preserve the current behavior of `base with ()` in this change. The
checker returns the checked base and emits no empty Core update.
Rejecting empty lists would be a second source break. If approved
separately, use [parse_non_empty_bracketed](parser/cursor.strat) with
the ordinary argument parser, test the empty list diagnostic, and
remove the identity case once the checker can rely on nonemptiness.

## Migrating programs

Add the direct-field rule and a nested example to the
[records section](../GUIDE.md#records-and-tuples). Describe the removal
and the evaluation order caveat there. Use a `text` fence for retired
syntax. Keep accepted guide examples complete and executable.

For a plain record, replace `mark with (point.x: 4)` with
`mark with (point: mark.point with (x: 4))`. Group changes to one
inner record in a single inner update so its invariant holds on the
combined value. Bind an effectful base once before selecting its fields.

Grouping can reorder effects. The old expression below evaluates
`f()`, `g()` and `h()` in that order.

```text
make_mark() with (point.y: f(), size: g(), point.x: h())
```

For plain values, bind the results in source order before construction.

```text
let mark = make_mark()
let y = f()
let size = g()
let x = h()
mark with (point: mark.point with (y, x), size)
```

For an owned non-plain base, prepare replacement values before moving
the base when ownership permits. An explicit copy may be necessary.
A mutable local also works when the place is writable and every
assignment preserves the required invariants. Copying a record that
contains a view does not grant write access through the view. Review
moves, borrows and temporary lifetimes at each use site. Avoid an
automatic rewrite that duplicates evaluation or introduces copies.

## Core approval

Read [Core](CORE.md), [Core decisions](CORE_DECISIONS.md) and the
[approved syntax](CORE_SYNTAX.md) before implementation. Submit the
following proposal to the lead. The language decision alone grants no
approval to change Core fields, meanings, invariants or documentation.

```text
RecordUpdate(base: Expression, variant: VariantIndex?, updates: FieldValue+)
FieldValue(index: FieldIndex, value: Expression, isProof: Bool)
```

Keep `Construct` and `RecordUpdate` distinct. An update evaluates a base
and inherits omitted fields. The base determines one variant for every
replacement. Keep the nonempty invariant on Core updates.

The consumer obligation is to represent exactly one direct field per
replacement. The current `FieldUpdate.path` admits multiple selectors.
It also permits each replacement to carry a different variant. Show how
the checker, specialization, MIR and prover currently construct or
traverse those paths for `mark with (size: 3)`. Explain which invalid
states the proposed form excludes. The current form can encode a
singleton path, so simplification alone may fall short of the approval
standard.

Resolve provenance explicitly. [Core](CORE.md) requires
selector origins on update paths. `FieldValue` carries the value
expression's origin. In `size: compute()`, that origin cannot identify
the label. Trace label diagnostics and all consumers of selector
origins. Request approval to treat direct labels like constructor
labels only if every required diagnostic and dependency survives.
Ordinary field projections still need their own selector origins.
Include the changes to both Core documents in the request.

While the lead reviews the proposal, work on syntax, migration examples,
tests and field checking against the approved form. If approval is
denied, keep emitting singleton paths in the existing representation.
Keep consumers correct for the full approved form. Revisit the proposal
with the lead if a consumer needs an additional guarantee. Introduce no
parallel representation, conversion pass or side table.

## Implementation sequence

One implementer owns the change through all passes. Keep the released
compiler as the bootstrap. Request independent reviews of correctness,
simplification and regression coverage.

### 1. Share argument syntax

- In [syntax](syntax/root.strat), replace the updates in
  `Expression.With` with `List[Argument]` and remove `syntax.Update`.
  Use the label node for explicit labels, the name node for shorthand
  and the value node for a missing label. Verify the diagnostic spans
  before removing the enclosing update node.
- In [the parser](parser/expressions.strat), retain the parenthesis
  requirement and use `parse_arguments`. Delete `parse_update` and the
  diagnostic that recommends field paths. Verify recovery at the colon
  after a dotted expression. Preserve the traversal and size proofs.
- Share argument traversal, size calculation, printing and layout in
  [syntax](syntax/), [parser checks](parser/check.strat) and
  [strat-format](../tools/strat-format/layout.strat). Remove the update
  printer and dotted label layout. Preserve the `with` keyword and
  parentheses when formatting nested updates.
- Keep `find_name_path` for module-qualified tagged strings.
  `member_depth` also bounds parser work. Remove only obligations that
  depended on parsing update labels.
- In [resolution](type_checker/resolve/walk.strat), resolve the base and
  argument values in source order. Labels select fields. They introduce
  no value references of their own.

### 2. Share supplied-field checking

Start with [construct and field_index](type_checker/root.strat) and
[fields.update](type_checker/fields.strat). Resolve the update's record,
substitution and singleton variant once. Preserve refinement unwrapping,
opaque access checks, cursor restrictions, shape dependencies and
invalidation when field indices change.

Share named field lookup, shorthand extraction, duplicate detection by
field index and argument checking. Keep the ordered list of checked
fields separate from the set of seen indices. Preserve the diagnostic
code and source position for each failure.

| Rule | Construction | Update |
|---|---|---|
| Field coverage | Require all fields | Inherit omitted fields |
| Positional argument | Allow for a single field | Require a name |
| Type arguments | Infer from context and arguments | Use the base substitution |
| Access | Check constructor visibility | Check the base and field access |
| Argument mode | Account for viewed construction and proof fields | Preserve update ownership and proof modes |

Keep these differences at the callers. Avoid a new checker context or a
collection of mode flags. Delete prefix overlap detection, implied path
lists and the loop over selector names. Once updates use named field
lookup, restrict `fields.select` to reads and remove its `update` flag.
Preserve the distinction between unknown labels and unknown field reads.

### 3. Apply the approved Core change

This step and the representation changes in the next two steps require
lead approval.

- Update [Core definitions](core/root.strat), [the walker](core/walk.strat)
  and the approved documents together. Reuse `FieldValue` and retain
  source order. Remove `FieldUpdate` and `Selector` once all uses are gone.
- In [field projection checking](type_checker/root.strat), retain the
  written name's origin on the projection when removing the temporary
  `Selector`. Keep the resolved variant, field index and projected type.
- Reuse field expansion in [specialization](specialization/root.strat).
  Delete `Expansion.updates`. Update [size change](prover/size_change.strat)
  and the `needless_binding`, `needless_copy` and `table_lookup` lints in
  [strat-lint](../tools/strat-lint/lints/).
- Audit persisted syntax and Core independently. Bump
  [format_version](database/tables.strat) once for incompatible stored
  layouts. Verify the codec and invalidation behavior even if only the
  surface change proceeds.

### 4. Lower direct fields in MIR

In [the MIR builder](mir/builder.strat), preserve the base operand and
the loans of all runtime operands through evaluation. Evaluate the base
first and skip erased fields. Initialize the temporary from the base,
then assign the evaluated replacements in source order. Project each
target with `field_projection(variant, update.index)`. Preserve target
type lookup, `store_as`, assignment origins and destruction of replaced
values. Delete `make_field_path` when unused. Share operand evaluation
with construction only where loan scopes and evaluation order agree.

### 5. Preserve verification and cost semantics

Use the same field selection in [verification](prover/lowering/verify.strat)
and [specification evaluation](prover/lowering/spec.strat). Remove
`find_update_path` after migrating its callers. Prefer the existing
[field_steps](prover/lowering/terms.strat) when the selected field type
is available. Verify the type against the instantiated declaration.

A direct field of a refinement can require internal projections through
its carrier. Preserve those steps. Keep `find_field_path` for contract
paths and retain `replace_path` and `widen_fields` wherever the internal
steps require them.

Check the invariant of the combined record after all replacements.
Verify nested replacement expressions independently. Preserve
[charge_projection_changes](prover/lowering/costs.strat) for each
replacement, including the distinction between proof assignments and
runtime transfers. A single field can change the owner's potential.
Require evidence of equivalent accounting before removing any charge.

## Regression plan

The decision to restrict update labels to direct fields retires
acceptance of dotted labels and type checking of overlapping paths.
It preserves the semantic claims below. Reuse existing tests where
they already establish a claim. Rename migrated tests to describe the
remaining behavior.

### Unit tests

- In [parser tests](parser/root.tests.strat), keep the postfix chain
  test with a direct label and shorthand. Add a separate rejection of
  `mark with (point.x: 4)`. Assert the parser code and exact position
  at the unexpected colon using the shared testing helpers.
- In [type checker tests](type_checker/root.tests.strat), replace the
  nested selector assertion with an assertion on field indices in
  source order. Replace the prefix overlap case with a collision
  between shorthand and an explicit label. Check `RepeatedField` at
  the second name.
- In [field tests](type_checker/fields.tests.strat), preserve the move
  of the matching parameter and field order when changing the Core
  pattern. Keep the value namespace test. Cover `id with (7)` on a
  single-field record and check `MissingLabel` at `7`.
- Check formatting of explicit nesting and member expressions on the
  right. Assert that a second formatting pass leaves the result unchanged.

### Whole programs

Paths below are relative to [integration-tests](../integration-tests/).

| Existing test | Action and claim |
|---|---|
| `inference/records/nested_with_update_omits_unchanged_fields_at_both_levels.strat` | Use an explicit inner update. Both records may omit unchanged fields. |
| `inference/records/types.repeated_field-with_rejects_duplicate_and_overlapping_field_updates.strat` | Rename to describe duplicate direct labels. Preserve the diagnostic. |
| `inference/records/types.repeated_field-with_rejects_duplicate_and_overlapping_field_updates_2.strat` | Retire the prefix overlap diagnostic. The parser rejection replaces it. |
| `codegen/feature/a_record_update_evaluates_its_fields_in_source_order.strat` | Declare direct fields in a different order from their replacements. Record the base and replacement calls. Assert one evaluation each, base first, and the correct final field values. |
| `prover/invariants/prover.invariant-nested_field_path_with_update_checks_inner_record_invariant.strat` | Replace `span.low:` with an explicit update of `interval.span`. The invalid inner span must still fail. |
| `prover/prover.cost-a_nested_record_update_pays_for_potential_absent_from_the_outer_type.strat` | Bind the wallet once. Increase the inner credit's budget with a direct update and replace the credit. Preserve the constant time bound and require `prover.cost`. |

Keep the direct potential increase, prepaid potential, refined record,
variant, ownership and view lifetime tests. Add a positive invariant
test for replacing both bounds together if no existing test covers it.
The first replacement alone must violate the invariant.

### Known defects

Reproduce each underlying obligation with supported syntax before
removing its dotted reproducer. Verify the intended diagnostic comes
from the operation under test. A parse failure proves neither claim.

- In `known-defects/inference/calls/`, replace the `label.count:`
  example with assignment through the viewed label of a mutable copy.
  Require rejection at the unwritable place. Check existing coverage
  for an explicit inner update that would move out of a view.
- In `known-defects/prover/invariants/`, update `band.low` and
  `band.high` explicitly. Keep the first percentage valid and the
  second invalid. Require the invariant diagnostic for the second.

Move each passing replacement into the active suite unless an existing
test already covers the exact claim. If a supported form still exposes
a defect, keep the minimal reproducer under `known-defects/` and record
the outstanding failure. Retire only the claim specific to dotted syntax.

## Verification and delivery

Work in a dedicated Git worktree. Run commands from its root. Use the
installed release for each edited package. For the full change the
expected package checks are

```sh
for package in syntax parser type_checker core specialization mir prover database
do
  strat test -C "strat/$package" || exit 1
done
strat test -C tools/strat-format
strat test -C tools/strat-lint
```

Run the integration runner on the changed active files and the focused
regressions above. Pass their paths after `--` in
`strat run -C integration-tests/runner --`. Use the checkout compiler
for programs that require the new language rules. When storage or
invalidation changes, build the checkout compiler as described in the
[README](../README.md) and run the incremental suite.

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain --name strat strat/driver
STRAT_COMPILER="$PWD/_build/toolchain/bin/strat" strat test --skip-proofs -C integration-tests/incremental
```

If the guide changes a Strat block, run the document checks.

```sh
strat run -C tools/strat-doctest -- *.md site/*.md
strat test -C _build/doctest
```

Search tracked sources for remaining dotted labels, obsolete diagnostics
and removed types. Account for every remaining hit. Check the final diff
for accidental changes to ordinary member access, place assignment,
contract paths and qualified tagged strings.

Push the implementation when ready, even if local checks are still
running. Open a pull request that records the language decision, the
Core decision, the exact retired test claims and any remaining defects.
Leave the full integration suite and standard library proofs to CI.
Fix failures and push again. Merge only after authorization and a
successful CI run.
