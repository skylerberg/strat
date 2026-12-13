# Known regressions

This document tracks stage0 test claims that stage1, the Strat compiler in this directory, does not yet satisfy.
Stage0, the retired OCaml compiler, is preserved at commit `6ee77d4c9`.

Entries are grouped by root cause and ordered by severity: soundness bugs, crashes and false rejections, pass architecture and missing infrastructure, and diagnostic quality.
The final section lists stage0 tests whose behavior now works in stage1 but still lacks a stage1 test.

Each entry cites its stage0 tests by path and line number at commit `6ee77d4c9` (for example, `git show 6ee77d4c9:stage0/test/prover_tests.ml`).
A fix makes stage1 satisfy the claim, adds a stage1 test, and removes the entry.

## Soundness bugs

### Escaping callback with `requires` chosen by `if`

When a function chooses between a callback with a `requires` clause and one without via `if` (for example, `let chosen = if flag { visit } else { other }; chosen(5)`), the prover accepts the call with zero errors instead of reporting `prover.requires`.
`check_escaping_callback_expr` in `strat/prover/lowering/verify.strat` runs only for record constructors and array literals, not `if` branches or `let` bindings.
At the call site, `find_callback_for_expr` in `strat/prover/lowering/verify_calls.strat` fails to resolve the SSA phi term produced by `if`.

- `stage0/test/prover_tests.ml:1954`

### Loop havoc on `match mut` borrows

A `for` loop that mutates a local through `match mut x { r => { r = 1 } }` does not havoc `x`, so the prover unsoundly proves `ensures result == 0` after the loop.
`build_operand` in `strat/type_checker/infer/operands.strat` builds the scrutinee of `match mut` as `Operand.Place(place)`, which drops the `mut` mode, rather than `BorrowMut(place)`.
`collect_changed_event` in `strat/prover/call_edges/walk.strat` therefore never records `x` as modified by the loop body.

- `stage0/test/prover_tests.ml:5766`

### Allocation cost of owned string and template literals

Lowering owned string literals (`"abc"`) and template literal elements (`Count"hey"`) in `strat/prover/lowering/verify.strat` charges zero allocations instead of one.
The prover therefore unsoundly accepts `cost allocations == 0` on a returned string literal.
It also rejects valid `cost allocations == 1` bounds on string literals, templates, and helpers that allocate a string literal—including `one()` in the amortized-allocation fixture (`prover_tests.ml:5652`), where amortized potential itself proves.

- `stage0/test/prover_tests.ml:1688`, `1690`, `1819`, `5652`

### Writes through temporary `mut`-returning calls

Assigning through a temporary mutable borrow returned by a call (such as `mut cell.part() = 7` or `mut holder.slot() = Positive(value: 9)`) lowers to a `core.Place` whose root is `PlaceRoot.Temporary(Call(..))`.
`write_evaluated_place` in `strat/prover/lowering/places.strat` returns early whenever `place.root` is not `Local`, silently dropping the write.
Dropping the write skips both `final(result)` prophecy resolution (causing valid callers to fail postconditions) and type-invariant checks on the written value.

- `stage0/test/prover_tests.ml:1324`, `1342`, `1345`, `1371`

### Renamed or swapped capability parameters in impl methods

`make_expected_signature` in `strat/type_checker/interface/impls.strat` calls `rename_as_written` on capability parameters by positional index instead of requiring their names to match the trait declaration.
Positional alpha-renaming causes three errors:

- An `impl` method that renames a trait method's capability parameter is accepted instead of rejected with `types.signature_mismatch`.
- An `impl` method that swaps two capability parameters across callback parameters while keeping both in `uses` is accepted instead of rejected with `types.signature_mismatch`.
- An `impl` method that swaps two callback capability parameters while keeping only one in `uses` is rejected with `types.impl_uses` instead of `types.signature_mismatch`.

- `stage0/test/interface_tests.ml:364`, `472`; `stage0/test/capabilities_tests.ml:627`

## Crashes and false rejections

### Grant checking of conditional `when` bound goals

When a specification clause's `when` condition supplies a trait bound needed by a call inside that clause (for example, `ensures pairs(box, right: 3) when Item: Shown`), inference accepts the call under the clause's local bounds.
`list_body_grant_requirements` in `strat/type_checker/grant_check/grant_check.strat` walks the core form with only the function's top-level bounds and panics with missing bound evidence.

- `stage0/test/infer_tests.ml:3008`

### Literal range loops with typed integer operators

A `for` loop over an untyped literal range local (`let range = 0..3; for index in range { total = total + index }` with `total: UInt8`) fails with `types.mismatched_integers`.
`find_elements_loop` in `strat/type_checker/infer/statements.strat` binds `index` as `view ?1`.
`list_possible_members` in `strat/type_checker/infer/unify.strat` does not unwrap `View`, so `check_literal_operands` in `strat/type_checker/infer/operators.strat` fails to unify `UInt8` with `?1` and `?1` later defaults to `Int64`.

- `stage0/test/infer_tests.ml:301`

### Associated-type bound laws in generic callers

In `edges_through_an_associated_type_bound`, stage1 now reports both `prover.circular_proof` and `prover.termination` through the associated-type bound `Holds.Inner: Size`.
However, stage1 also rejects the valid generic function `measure[Item: Holds]` with `prover.ensures` (`result >= 1`, solver incomplete).
`measure` fails even without the circular `Leaf` impl because the prover does not discharge `Size.at_least_one` for `Item.Inner`.

- `stage0/test/prover_tests.ml:396`

### Size-change bounds across boolean locals

Size-change analysis in `strat/prover/size_change/summarize.strat` preserves pattern bindings inside loops, but `walk_expr` immediately joins the true and false states of short-circuit connectives (`let ready = flag && { next = own inner; true }`).
`State` tracks no per-local condition outcomes, so a recursive call guarded by `if ready` loses the `next < node` relation and fails with `prover.termination`.

- `stage0/test/size_change_tests.ml:512`

## Pass architecture and missing infrastructure

### Whole-package frontend error barriers

Stage1 aborts the entire checked package in `strat/pipeline/frontend.strat` after any resolution, interface, or inference error instead of isolating broken definitions.
This barrier accounts for four stage0 divergences:

| Area | Stage0 behavior | Stage1 behavior | Stage0 tests |
|---|---|---|---|
| Patterns | Checks `let Full(..) = wrapper` for `patterns.refutable` when an unrelated field type fails to resolve; suppresses cascading `types.unknown_variant` on the broken type | Stops at `resolve.unknown_name` before pattern checking (`patterns_tests.ml:114` avoids `types.unknown_variant` only because inference never runs) | `patterns_tests.ml:114`, `118` |
| Sealed number traits | Reports `package.sealed_trait_impl` on user `impl SignedInteger` / `impl FloatingPoint` | `interface.check_impl` fails first on missing supertraits and methods (`types.missing_required_impl`, `types.missing_member`, `types.unsatisfied_bound`), aborting before `package_checks.check_sealed` runs | `package_checks_tests.ml:11` |
| `Shared` capability rules | Reports `types.unsatisfied_bound` (`Storable`) and `capabilities.not_available` / `capabilities.lambda_uses` (`Tasks`) in one file | Stops after `Pass.Interfaces` reports `types.unsatisfied_bound` before `Pass.Inference` runs (the `Shared`, `Tasks`, and `Storable` rules themselves are implemented and unit-tested) | `codegen/shared_tests.ml:47` |
| Proving and template checks | Proves callers unaffected by an error in another function's body, signature, or trait method, and skips only a broken template check while proving callers | Stops at the first frontend error before proving unaffected definitions or template callers | `prover_tests.ml:1082`, `1112`, `1144`; `codegen/evaluate_tests.ml:58` |

### Unknown manifest capability grants

`grants.resolve_grant` in `strat/type_checker/interface/grants.strat` collects unresolvable bare grant names (such as granting `Ledger` instead of `store.ledger.Ledger`) into `Grant.unknown`, and `project_diagnostics.Problem.UngrantedCapability` already defines the diagnostic.
`finish_frontend` in `strat/pipeline/frontend.strat` never emits `Grant.unknown`, so only `capabilities.not_granted` appears at the call site.

- `stage0/test/capabilities_tests.ml:304`

### Core-IR invariant linter

Stage1 has no pass equivalent to stage0's `Core_lint` to check core-IR invariants (operand and expression type agreement, declared locals, and call argument/parameter agreement).
Malformed core forms produced by lowering or derive therefore reach later passes unchecked.

- `stage0/test/core_tests.ml:403`

### Unstructured compiler bug reports

Stage1 reports internal compiler bugs with `Panic.crash`.
`Panic.crash` carries a message and stack trace, but it omits the compiler stage, an innermost-first context stack (such as `"while lowering example.Point"`), and a catchable representation for in-process tests.

- `stage0/test/compiler_bug_tests.ml:7`, `13`, `25`, `35`, `46`; `stage0/test/codegen/failure_tests.ml:113`

### Extra branch in MIR lowering of `&&`

Derived `Equal.equal` short-circuits at runtime, but `lower_truth_value` in `strat/mir/builder/builder.strat` emits a conditional branch on the final operand of `&&` instead of assigning it directly to the result local.
A two-field derived `Equal.equal` therefore emits two `if (` branches in C instead of one.

- `stage0/test/codegen/source_tests.ml:34`

### Source location on `todo` constant evaluation

Evaluating a constant whose MIR hits `todo` marks dependent tests `Incomplete` and still runs unaffected tests.
However, `evaluator.Stop.TodoReached` in `strat/evaluator/value.strat` omits the `todo` terminator's source location (`at file:line:col`).

- `stage0/test/codegen/lowering_tests.ml:74`

## Diagnostic quality and provenance

### Literal default-type and decision provenance

`Unifier` in `strat/type_checker/infer/unify.strat` does not record where an untyped numeric literal took its default type `Int64` or where an earlier statement fixed a literal local's type.
Downstream `types.mismatch` and `types.unsatisfied_bound` diagnostics therefore omit the origin explanation, secondary notes at the defaulting site, and `"Declare \`x\` with a type."` suggestion.
`infer_tests.ml:586` checks that `"Declare ... with a type"` is omitted when the expected type is `Bool`, and fails because the default-origin explanation itself is absent.
For a literal local used at three conflicting types (`infer_tests.ml:223`), `#2096` eliminated the duplicate errors so stage1 reports one mismatch, but the `"An earlier statement decided..."` explanation is still absent.

- `stage0/test/infer_tests.ml:215`, `223`, `507`, `586`, `604`, `624`, `633`, `741`, `749`, `780`

### Generic `types.cannot_infer` message and coarse span

`Unifier` does not record the role or syntax node of an allocated type or value unknown (type parameter, value parameter, empty list literal, or empty map literal).
`report_undetermined` in `strat/type_checker/infer/solver.strat` emits `"cannot infer type; add a type annotation"` at the enclosing statement frame instead of naming the undecided parameter or literal at its subexpression span.

- `stage0/test/infer_tests.ml:1408`, `1414`, `1418`, `1423`, `1881`, `1972`, `2350`

### Numeric-domain narrowing provenance

When an operation narrows a literal variable's numeric domain—via a sealed trait method (`SignedInteger`), a conditional impl bound (`UnsignedInteger`), unary negation (`NegatedUnsigned`), or an out-of-range integer pattern (`IntegerPatternOutOfRange`)—`narrow_variable` in `strat/type_checker/infer/solver.strat` intersects the domain and discards the narrowing cause.
A later incompatible type check therefore falls back to generic `types.mismatch` or `types.mismatched_integers` instead of reporting `types.no_impl`, `types.unsatisfied_bound`, `types.negated_unsigned`, or `types.literal_out_of_range` at the narrowing site.

- `stage0/test/infer_tests.ml:252`, `288`, `297`, `453`, `721`

### Fail-fast inference diagnostics

Stage1 returns `Err(Stopped)` or exits before `final_type_checks` on the first error in a call or body, omitting secondary diagnostics that stage0 accumulated:

| Missing secondary diagnostic | First error that stops checking | Stage0 tests |
|---|---|---|
| `types.redundant_mode` on `own` applied to `view String` | `types.mismatch` before `final_type_checks` | `infer_tests.ml:830` |
| Additional `types.missing_label` diagnostics | First unlabeled argument in `list_argument_indexes` | `infer_tests.ml:1574`, `1579` |
| Second `types.out_of_order` on swapped tuple fields | First out-of-order argument in `list_argument_indexes` | `infer_tests.ml:1595` |
| `types.string_addition` in an extra argument | `types.positional_after_labeled` before checking argument expressions | `infer_tests.ml:957` |
| `types.unsatisfied_bound` on `core.Add[String].add(1, 2)` | `types.mismatch` on argument `2` against `String` before solving `Add[String]` | `infer_tests.ml:2285` |

### Suppressed `copy()` advice for copyable views

`holds_view_for_owner` in `strat/type_checker/infer/conversions.strat` returns `false` when `is_copyable && is_view_of_owner`.
That inverted guard suppresses the `copy()` advice in `strat/type_checker/inference_diagnostics/helpers.strat` for copyable types such as `String` and `Cell` when a view is passed where an owned value is expected.

- `stage0/test/ownership_tests.ml:1141`, `1425`

### Desugaring context in `for`-loop capability errors

`check_callee_uses` in `strat/type_checker/infer/capabilities.strat` passes only `origin.node()` into `Subject.Call`, dropping `core.Desugaring.ForLoop`.
`describe_call` therefore reports `"this call"` instead of naming the `for` loop, even though `front_diagnostics.describe_call` already supports `Some(ForLoop)`.

- `stage0/test/capabilities_tests.ml:88`

### Prover diagnostic notes, cross-file clauses, and withheld callees

Three diagnostic fields are partially wired but dropped before rendering in `strat/prover/diagnostics/describe.strat`:

- `describe.strat` discards `cited` and always emits `notes: []`; `verify_bitvector_assertion` in `strat/prover/lowering/verify.strat` also omits `cited` for assertions inside law proofs.
- `describe.strat` does not receive `FileTable`, so it cannot format the file path and line number of a callee's clause in another file.
- `lower.strat` hardcodes `withheld: [:]`, so `describe_withheld` never names a non-returning callee whose contract was withheld from a specification.

- `stage0/test/prover_tests.ml:3280`, `3334`, `3578`, `3623`

### Own `ensures` spans and final-`if` refutation

`verify.strat` reports a function's own postcondition failure at `postcondition.origin` rather than `return_origin`, unlike inherited trait postconditions.
Failures on `?` early returns and `let ... else` returns therefore point to the `ensures` clause instead of the return expression.
(The earlier duplicate failure on the `let` binding itself is fixed.)
For a `mut` parameter whose `ensures` fails in one branch of a final `if`, `verify_control_expr` merges the branches into an SSA phi before checking the postcondition once, so the refutation query is not valid and `"always fails when reached"` is omitted.

- `stage0/test/prover_tests.ml:1852`, `3425`, `3430`

### Prover diagnostic deduplication across paths

`strat/prover/core/prover.strat` deduplicates failures by `(location, instance, obligation)`.
Identical failures at distinct source locations on different paths (such as two `items[index]` expressions in the branches of an `if`) therefore emit separate diagnostics.
The two concurrent early-exit postcondition tests currently emit one `prover.ensures` only because the `ensures`-span bug above collapses both `return` statements onto `postcondition.origin`; fixing return spans will expose the same deduplication gap there.

- `stage0/test/prover_tests.ml:3631`, `5290`, `5626`

## Fixed or working, awaiting tests

These stage0 tests either now pass in stage1 after recent compiler changes or failed earlier due to probe-harness bugs rather than compiler defects.
Each entry stays here until a stage1 test covers it.

| Area | Stage1 status | Stage0 tests |
|---|---|---|
| Type inference error recovery | `#2096` removed `Type.Error`; type-argument arity errors and unknown variants now report `types.arity` and `types.unknown_variant` without crashing, and commit `3f6716a87` stops before inference on an invalid `IntoCursor.Cursor` | `infer_tests.ml:1785`, `2112`, `2120`, `2327` |
| Core-form probe harness | Operator calls (`+`, `<` on `Self`) and derived `Equal.not_equal` lower correctly; earlier probes failed because `list_checked_core_at` filtered to `Origin.Written` instead of `origin.node()`, and `frontend.inferences` omits prebuilt `standard` | `infer_tests.ml:857`, `871`; `core_tests.ml:469` |
| Derived impls and interface adaptation | `derive.strat` skips derived impls on duplicate types, and `interface/impls.strat` adapts impl method signatures and scopes under the trait's bounds; unit tests can verify both directly | `derive_tests.ml:69`; `interface_tests.ml:640`, `657` |
| Core clauses read by the prover | Both fixtures check cleanly with no abort; the prover reads a contract's clauses as `core.Expression`s over the function's parameters, a loop's invariant as a `core.LoopClause` of `While`, and a `proof` block as a `Proof` statement | `mir_tests.ml:693`, `793` |
| MIR call-edges probe harness | `call_edges` works for `Int64.max` and derived `Equal` impls once `ProbeStore.prepare_proof` loads the prebuilt `standard` library's `core.BodyPart`s and `core.ContractPart`s | `mir_tests.ml:1149`, `1320` |
| Mutually recursive inductive laws | Both derived `Ordered` and `Hash` fixtures prove without stack overflow after `#2243` and `#2292` | `prover_tests.ml:289`, `328` |
| Circular proof and law detection | `#2243` detects circular restated clauses, circular law proofs (derived impl, function value, generic impl, subtrait), and circular mutually parameterized invariants (`Alternating` is circular in stage0); `prover_tests.ml:401` omits the secondary `prover.law` | `prover_tests.ml:276`, `382`, `388`, `401`, `478`, `800` |
| Non-returning calls in specifications and lambdas | `#2243` withholds postconditions and axioms of aborting or non-returning callees and isolates uncalled lambda bodies | `prover_tests.ml:1980`, `1983`, `2026`, `2039`, `2060` |
| Conditional loop cost and match-guard mutations | `#2243` proves conditional loop costs (with wording `"may not be preserved"`) and propagates earlier match-guard mutations to later arms | `prover_tests.ml:869`, `1493` |
| Derived methods without `patterns.unreachable_arm` | Commit `5f7e624d3` removed unreachable arms from derived `Encode` law proofs; all three fixtures prove | `prover_tests.ml:325`, `3561`, `5272` |
| Escaping view of a `mut` parameter | Stage1 omits the `view List` type suggestion and advises accepting a `view` parameter (shorter wording than stage0, matching its read-only sibling probes) | `ownership_tests.ml:325` |
| Codegen conditional-`uses` copies and `#line` directives | Conditional-`uses` specialization works (earlier probes matched `strat_runtime_panic` in the C preamble), and `#2027` fixed per-statement `#line` directives and relative `SitePosition.Node` (`source_tests.ml:225` and `247` use `"Truss"` in stage0's test names) | `codegen/source_tests.ml:225`, `247`, `287`, `304`, `368` |
| Runtime signals and cross-package `SeededTasks` | Signal runtime matches stage0 (earlier probe did not block `SIGUSR1`/`SIGTERM` before launch); `list_capability_impls` resolves cross-package `provide tasks.SeededTasks.new`, leaving only the multi-thread coroutine test to re-add | `codegen/program_tests.ml:449`; `codegen/concurrent_tests.ml:149` |
| Unported end-to-end module test suite | The `types.not_a_value` error on standard library tests is fixed and CI runs `standard/**/*.tests.strat`; 144 standalone tests from `stage0/test/codegen/modules/` remain unported | `codegen/module_tests.ml:34` |
