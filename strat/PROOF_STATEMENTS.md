# Proof statements

## Language decision

In a function body, `proof` marks one statement as erased. The statement follows ordinary parsing and scope rules. A block creates a scope. A binding or choice introduces names in the surrounding scope. A prefixed statement never supplies a runtime value.

```text
proof choose witness in 0..items.length() where items[witness] == target
proof assert items[witness] == target
proof var steps: Integer = 0
proof steps += 1
```

An explicit proof block admits local mutable bindings. At the top level of a `proof fun`, declare a mutable binding with `proof var`. Permission to update proof state alone does not introduce a proof block. The following variable ends at the closing brace.

```text
proof {
  var steps: Integer = 0
  steps += 1
  assert steps == 1
}
```

A prefixed nonbinding statement has the same typing, flow narrowing, proof obligations and erasure as the statement inside braces. A theorem call can establish a fact for the prover. Type narrowing inside the proof ends at its boundary. An unused Boolean still requires an explicit assertion. A prefix covers a complete conditional or match, including every branch.

## Boundaries

Keep the existing placement rules for proof blocks, bindings and choices. A direct `proof choose` in a proof function could supply its result with an arbitrary witness. Keep that witness inside a nested proof block. Preserve existing nested proof statements and reject two prefixes on the same statement. Tests retain their ordinary executable assertions.

An explicit proof binding or choice enters specification context. Writable proof statements may update proof state. They cannot update runtime state, propagate an error to runtime code or transfer control out of erased code. Runtime code cannot read a proof binding. Existing restrictions on `proof val ... else` and read-only formulas remain.

The parameter or field declaration still determines erasure of an argument or field initializer. A statement prefix erases the entire statement. Marking individual arguments and initializers is a separate language decision.

## Implementation

Represent the prefix once as a syntax statement enclosing the written statement. Give each its own source span. Ordinary expression consumers then cannot mistake a prefixed expression for a block result, an arm value or an inferred lambda's error propagation. Parse the operand with the ordinary statement parser without accepting a second prefix.

Resolution changes specification context while retaining declarations in the surrounding scope. Elaboration keeps binding and choice statements in that scope. Other statements use the existing Core proof block and restore incoming flow facts. A written block needs only one Core block. The runtime walk skips proof statements and erased bindings. Core and its serialization stay unchanged.

Exercise the parser, formatter, resolver, type checker, prover and runtime behavior. Compare braced and unbraced assertions for narrowing. Check shadowing, local mutation, invalid control flow, unused values, witness isolation, theorem postconditions, branch coverage and runtime erasure. Preserve existing programs without a source migration.
