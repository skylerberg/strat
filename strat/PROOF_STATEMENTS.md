# Make `proof` a statement modifier

## Proposed language decision

At the start of a statement in a function body, `proof` introduces one erased statement. The statement determines scope. A block introduces a nested scope. A binding introduces a name in the enclosing scope.

Today the [parser](parser/statements.strat) recognizes `proof let`, `proof var`, `proof choose` and `proof { ... }` separately. A theorem call, assertion or assignment needs braces even when it is the only statement in the block. Give all of these forms the same prefix rule.

For example, the [index search](../integration-tests/prover/proof_choose_binds_witness_for_loop_invariant.strat) already uses an erased witness in a loop invariant. Under the proposal, a function could also use that witness in a single assertion without braces.

```text
proof choose witness in 0..items.length() where items[witness] == target
proof assert items[witness] == target
var index: UInt64 = 0
```

The first statement proves existence and binds the witness. The second checks an assertion. Only the third initializes runtime storage. The prefix tells the reader that choosing a witness performs no runtime search.

## Scope and evaluation

| Source | Meaning |
|---|---|
| `proof let start = count.steps` | Later specifications in the same scope can read `start`. |
| `proof { let start = count.steps }` | The binding ends at the closing brace. |
| `proof var added: Integer = 0` | Later proof statements can update `added`. |
| `proof added += 1` | Same effect as `proof { added += 1 }`. |
| `proof lemma(x)` | Same obligations and postconditions as `proof { lemma(x) }`. |
| `proof if ready { assert valid(x) }` | The prefix covers the entire conditional, including any `else` branch. |

Use ordinary statement boundaries, including line continuations. A prefixed expression follows the usual rule for an unused result. A final proof statement cannot supply a function's runtime return value. Keep `assert` explicit. Writing `proof valid(x)` for a Boolean predicate would discard a value.

Preserve the current placement rules for proof blocks, bindings and `choose`. In particular, bare `choose` remains valid in theorems and proof blocks. Keep `choose` available as an identifier in calls such as `choose(1, 2)`. Reject a repeated prefix on one statement.

Preserve the existing restrictions on proof code. A proof cannot mutate runtime state, transfer control out of erased code or supply a runtime value. Keep the restriction on `proof let ... else`. A prefix grants no additional effects to a binding initializer or witness predicate.

## Implementation sequence

1. **Represent the prefix once in source syntax.** In [syntax](syntax/root.strat) and the [statement parser](parser/statements.strat), separate the optional prefix from the statement form. Reuse ordinary statement parsing after the prefix. Keep the written block boundary and source spans. Remove the separate prefix flags on syntax bindings and choices once their consumers use the shared representation. Update syntax traversal, size accounting, printing and [formatting](../tools/strat-format/layout.strat) together. Preserve braces where the author wrote them.
2. **Check placement and resolve names.** Centralize entry into proof context in [parser validation](parser/check.strat) and [resolution](type_checker/resolve/walk.strat). Restore the previous specification context after the statement. Retain declarations introduced in the enclosing scope. A written block still restores its local scope. Check that an initializer resolves a shadowed name to the previous binding.
3. **Elaborate into existing Core.** Preserve the existing Core forms for erased bindings, choices and proof blocks. For other prefixed statements, reuse the proof block path with one statement. Keep the [type checker's](type_checker/root.strat) distinction between read-only specification expressions and proof statements that can write proof state. Check the prefixed statement before selecting a block's tail expression. Preserve diagnostic origins and unique node identities.
4. **Audit consumers and document the rule.** Check inference restrictions, proof obligations, runtime traversal and syntax consumers in tools. Verify that a theorem's postcondition reaches the next statement and that erasure removes its arguments too. Update the [guide](../GUIDE.md#theorems-proof-blocks-by-bit_vector-and-by-evaluation) with the scope distinction and one short example. Keep existing source valid. No bulk rewrite is needed.

The plan requires no change to Core or its syntax document. If a case cannot use the frozen representation, present the minimal program and consumer obligation for lead review before changing Core.

## Regression coverage

The decision replaces the requirement for braces around a single nonbinding proof statement. Retain the existing claims about witness scope, existence, erasure and restricted access.

- Test parsing and formatting of a multiline call, a conditional with `else` and a proof statement at the end of a function. Check that formatting preserves the distinction between a binding and a block.
- Pair a successful use of a prefixed binding in a later invariant with a rejected use of a block-local binding after the block. Keep the [witness invariant test](../integration-tests/prover/proof_choose_binds_witness_for_loop_invariant.strat).
- Prove a postcondition that needs a prefixed theorem call. Reject a false prefixed assertion. Check an update to a proof variable and reject the same update to a runtime variable.
- Reject a discarded Boolean, a runtime read of a witness and a return from erased code. Check diagnostic codes and source positions in the owning passes.
- Compare a single prefixed statement with its braced equivalent in focused code generation tests. Check runtime behavior in integration tests and inspect erasure in the owning compiler package.

Run the edited package and tool tests and the affected integration cases. Run the document tests if the guide gains executable examples. Leave the full suite to CI.

## Separate decision about arguments and fields

The proposed rule covers statements. A runtime expression can still contain erased subexpressions. In [this call](../integration-tests/codegen/feature/proof_parameters_erase_at_runtime.strat#L86), the signature marks the last two arguments as proof parameters.

```text
let next = increment_with_witness(4, expected: 5, trace: mut trace)
```

Likewise, in `TrackedCount(value: count.value + 1, steps: count.steps + 1)`, the field declaration makes only the second addition proof arithmetic. Prefixing the whole statement would erase the runtime computation too. Decide separately whether to require a marker on individual arguments and field initializers. This proposal leaves both unchanged.
