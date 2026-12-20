# Known regressions

This document tracks stage0 test claims that stage1, the Strat compiler in this directory, does not yet satisfy and that cannot be expressed as `integration-tests/known-defects/` tests.
Stage0, the retired OCaml compiler, is preserved at commit `6ee77d4c9`.

Entries are grouped by root cause: pass architecture and missing infrastructure, and diagnostic quality and provenance.
Defects that can be expressed as whole-program pass/fail or diagnostic-code claims live under `integration-tests/known-defects/`.

Each entry cites its stage0 tests by path and line number at commit `6ee77d4c9` (for example, `git show 6ee77d4c9:stage0/test/prover_tests.ml`).
A fix makes stage1 satisfy the claim, adds a stage1 unit test, and removes the entry.

## Pass architecture and missing infrastructure

### Unknown manifest capability grants

`resolve.resolve_grant` in `strat/type_checker/resolve/grants.strat` collects unresolvable bare grant names (such as granting `Ledger` instead of `store.ledger.Ledger`) into `Grant.unknown`, and `project_diagnostics.Problem.UngrantedCapability` already defines the diagnostic.
`strat/pipeline/frontend_database.strat` never emits `Grant.unknown`, so only `capabilities.not_granted` appears at the call site.

- `stage0/test/capabilities_tests.ml:304`

### Core-IR invariant linter

Stage1 has no pass equivalent to stage0's `Core_lint` to check core-IR invariants (operand and expression type agreement, declared locals, and call argument/parameter agreement).
Malformed core forms produced by lowering therefore reach later passes unchecked.

- `stage0/test/core_tests.ml:403`

### Unstructured compiler bug reports

Stage1 reports internal compiler bugs with `Panic.crash`.
`Panic.crash` carries a message and stack trace, but it omits the compiler stage, an innermost-first context stack (such as `"while lowering example.Point"`), and a catchable representation for in-process tests.

- `stage0/test/compiler_bug_tests.ml:7`, `13`, `25`, `35`, `46`; `stage0/test/codegen/failure_tests.ml:113`

### Extra branch in MIR lowering of `&&`

`lower_truth_value` in `strat/mir/builder/builder.strat` emits a conditional branch on the final operand of `&&` instead of assigning it directly to the result local.
The stage0 fixture used a conjunction of two field comparisons in a generated equality method.

- `stage0/test/codegen/source_tests.ml:34`

## Diagnostic quality and provenance

### Generic `types.cannot_infer` message

The diagnostic does not name the missing type or value parameter.

- `stage0/test/infer_tests.ml:1408`, `1414`, `1418`, `1423`, `1881`, `1972`, `2350`

### Fail-fast pattern diagnostics

`strat/type_checker/infer/patterns.strat` suppresses secondary pattern diagnostics of the same code after reporting the first error:

| Missing secondary diagnostic | First error that stops reporting | Stage0 tests |
|---|---|---|
| Additional `types.missing_label` diagnostics in record patterns | First unlabeled field (`had_field_error`) | `infer_tests.ml:1574`, `1579` |
| Second `types.out_of_order` on swapped tuple pattern fields | First out-of-order field (`reported_out_of_order`) | `infer_tests.ml:1595` |

### Desugaring context in `for`-loop capability errors

`check_callee_uses` in `strat/type_checker/infer/capabilities.strat` passes `inference_diagnostics.Subject.Call`, dropping `core.Desugaring.ForLoop`.
`describe_call` therefore reports `"this call"` instead of naming the `for` loop, even though `front_diagnostics.describe_call` already supports `Some(ForLoop)`.

- `stage0/test/capabilities_tests.ml:88`

### Prover diagnostic notes, cross-file clauses, and withheld callees

Three parts of a prover diagnostic are missing from what `strat/prover/diagnostics/describe.strat` renders:

- `describe.strat` gives a prover diagnostic no note. A call with an unproved precondition has no note at the `requires` clause.
- `describe.strat` does not receive `FileTable`, so it cannot format the file path and line number of a callee's clause in another file.
- `lower.strat` hardcodes `withheld: [:]`, so `describe_withheld` never names a non-returning callee whose contract was withheld from a specification.

- `stage0/test/prover_tests.ml:3280`, `3334`, `3578`, `3623`

### Own `ensures` spans and final-`if` refutation

`verify.strat` reports a function's own postcondition failure at `postcondition.origin`.
Failures on `?` early returns and `let ... else` returns therefore point to the `ensures` clause instead of the return expression.
For a `mut` parameter whose `ensures` fails in one branch of a final `if`, `verify_if_expr` merges the branches into an SSA phi before checking the postcondition once, so the refutation query is not valid and `"always fails when reached"` is omitted.

- `stage0/test/prover_tests.ml:1852`, `3425`, `3430`

### Prover diagnostic deduplication across paths

`strat/prover/core/prover.strat` deduplicates failures by `(location, instance, obligation)`.
Identical failures at distinct source locations on different paths (such as two `items[index]` expressions in the branches of an `if`) therefore emit separate diagnostics.
The two concurrent early-exit postcondition tests currently emit one `prover.ensures` only because the `ensures`-span bug above collapses both `return` statements onto `postcondition.origin`; fixing return spans will expose the same deduplication gap there.

- `stage0/test/prover_tests.ml:3631`, `5290`, `5626`
