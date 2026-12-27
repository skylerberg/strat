# Remove per-variant invariant blocks

## Language decision

A sum type owns the invariants that apply to its variants. Remove the
`{ invariant ... }` block from variant declarations. A variant consists of
an optional `indirect`, its name and an optional parenthesized field list.
A brace after the declaration is a syntax error, including on the next line.
An unbraced `invariant` after the last variant still belongs to the sum.

This change breaks source compatibility. Reject every old block so that a
program cannot silently lose a proof obligation or a runtime check.

## Migration

Replace the claim about variant field invariants in
[the guide](../GUIDE.md#variant-types-and-variant-unions) with a worked
migration. The old declaration places the bound on `Percent` directly.

```text
type Reading =
  | Percent(value: UInt8) { invariant self.value <= 100 }
  | Missing
```

Move the condition after the complete variant list. Guard it with the tag
and bind the payload in the pattern.

```text
type Reading =
  | Percent(value: UInt8)
  | Missing
  invariant self is Percent(value) ==> value <= 100
```

The bound applies to every `Reading.Percent`, even when the expected type
is the variant itself. `Missing` satisfies the implication unconditionally.
The payload remains a `UInt8`.

Move each condition to a separate guarded clause. Preserve the order of
existing type clauses, then append the migrated conditions in declaration
order. Replace bare field references and projections such as `self.value`
with the corresponding pattern bindings. Choose names that avoid capture.
For a fieldless variant, write `invariant self is Enabled ==> is_enabled`.
A `match self` expression can express distinct conditions for several tags.
Unconstrained arms return `true`.

A named refinement such as `type SmallPercent: Reading.Percent invariant
self.value <= 100` constrains only uses of `SmallPercent`. A caller can
still construct an unrestricted `Reading.Percent` if the sum has no bound.
A refined payload changes the field type. Use the guarded sum invariant
when preserving the existing constructor and decoder contracts.

## Compiler changes

The [type checker](../strat/type_checker/invariants.strat) currently narrows
`self` for each variant block and synthesizes an implication guarded by a
tag test. It stores the implication with the sum's other invariant expressions
in Core. The prover and checked construction consume those expressions.
An explicit guarded clause already represents the same obligation.

Keep the [Core form](../strat/CORE_SYNTAX.md), invariant classification,
dependency tracking and downstream passes unchanged. Make the following
edits together so that every consumer uses the same syntax tree.

1. **Syntax.** Remove `invariants` from `VariantDeclaration` in
   `strat/syntax/root.strat`. Remove the expression count from `size.variant`
   and the expression traversal from `walk.strat`. In `printer.strat`,
   remove the invariant subforms. Parenthesize the variant exactly when
   `fields` is `Some(_)`, including an explicit empty list.
2. **Parsing.** Delete `parse_variant_invariants` in
   `strat/parser/definitions.strat`. End `parse_variant` after the optional
   fields and construct the smaller declaration. Leave the brace unconsumed
   so the ordinary end-of-definition check reports it. Keep
   `parse_type_clauses` after the complete list. Remove the per-variant
   condition loop in `strat/parser/check.strat` and retain field checks.
3. **Name resolution.** In `strat/type_checker/resolve/walk.strat`, retain
   resolution of every variant field type. Remove the second traversal
   that opens a scope for each block. Only records bind bare field names
   for type clauses. Patterns in sum invariants introduce their own bindings.
4. **Type checking.** In the type loop in `strat/type_checker/root.strat`,
   extract the clauses from `TypeDefinition` once. Skip empty lists before
   taking the definition's selections. Pass the clauses directly to
   `invariants.check`. Delete `has_clauses`, the redundant definition
   destructuring and the entire per-variant lowering loop in
   `strat/type_checker/invariants.strat`. Keep the shared receiver, potential
   checks and classification of runtime and specification invariants.
   A declaration with only a potential clause still requires checking.
5. **Formatting.** In `tools/strat-format/layout.strat`, delete
   `has_variant_invariants`, `layout_variant_invariants` and their call sites.
   Replace `has_fields_or_clauses` with a predicate for a nonempty field
   list. Preserve an existing line break when any variant has a nonempty
   payload. Otherwise let the document group choose the layout. Inline
   the remaining use of `layout_invariant` into `layout_type_clause`.

## Regression coverage

### Retire the claims specific to the removed syntax

The language decision above retires the following claims.

| Test | Claim retired |
| --- | --- |
| `integration-tests/parser/a_variant_invariant_reads_a_field_through_self.strat` | A variant block can project a payload field from a narrowed `self`. |
| `integration-tests/parser/a_variant_without_fields_can_declare_an_invariant.strat` | A fieldless variant accepts a block. |
| `integration-tests/known-defects/parser/a_variant_s_invariant_block_can_start_on_the_next_line.strat` | A block on the next line should parse successfully. |
| `strat/parser/root.tests.strat` | The parser attaches conditions to a variant and diagnoses `break` inside the block. |
| `strat/type_checker/root.tests.strat` | The checker synthesizes a tag implication for a variant block. |
| `tools/strat-format/layout.tests.strat` | The formatter preserves a block inside the variant list. |

Delete the three integration files, including the skipped known defect.
Remove the checker and formatter tests for the retired behavior. Replace
the parser test with focused cases using `expect_error`. Use a valid
condition inside each block so that an invalid expression cannot account
for rejection. Check `diagnostic.ParserCode.UnexpectedToken` at the opening
`{` for a payload variant before another variant and a fieldless final
variant. Cover the next-line brace from the known defect separately.
Verify that a trailing unbraced clause still parses on the enclosing type.

### Preserve construction and decoding obligations

Rename the migrated files and test descriptions to identify the sum
invariant. Keep the two constructor tests separate because their expected
result types exercise distinct obligations.

| Existing test | Migration and expected result |
| --- | --- |
| `integration-tests/prover/prover.invariant-a_variant_invariant_applies_when_constructing_the_sum.strat` | Add `invariant self is Started(count) ==> count > 0` after `Finished`. Returning `Event.Started(count: 0)` as `Event` reports `prover.invariant`. |
| `integration-tests/prover/prover.invariant-a_variant_invariant_applies_when_constructing_the_variant.strat` | Use the same clause. Returning the same value as `Event.Started` also reports `prover.invariant`. |
| `integration-tests/codegen/runs/decoder_checks_variant_invariant.strat` | Use the migrated `Reading` declaration. Keep `Raw` unrestricted. Decoding the encoded `Raw.Percent(value: 101)` as `Reading` returns `Err(InvalidValue(..))`. |
| `standard/binary.tests.strat` | Give `BoundedChunk` the clause `invariant self is Data(size) ==> size <= 16`. Decoding `[1, 17]` still returns `Err(InvalidValue(..))`. |
| `strat/pipeline/reflection.tests.strat` | Rename the test only. Its existing sum invariant passes unchecked `self` to a function, so the `Constructible` bound still fails with `diagnostic.TypesCode.UnsatisfiedBound`. |

## Verification

Run these checks from the worktree root with the installed release during
implementation. The runner command uses the proposed names for the three
migrated integration tests.

```sh
strat test -C strat/syntax
strat test -C strat/parser
strat test -C strat/type_checker
strat test -C strat/pipeline
strat test -C tools/strat-format
strat test -C standard --skip-proofs binary.tests.strat
strat run -C integration-tests/runner -- \
  integration-tests/prover/prover.invariant-a_sum_invariant_applies_when_constructing_the_sum.strat \
  integration-tests/prover/prover.invariant-a_sum_invariant_applies_when_constructing_the_variant.strat \
  integration-tests/codegen/runs/decoder_checks_sum_invariant.strat
```

If the guide adds an executable Strat example, run the documentation checks.

```sh
strat run -C tools/strat-doctest -- *.md site/*.md
strat test -C _build/doctest
```

Review the diff for remaining block syntax outside rejection cases and
historical examples. Confirm that no consumer reads variant invariant
lists. Leave the full integration suite, bootstrap and standard library
proofs to CI.
