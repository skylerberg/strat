# Remove Decomposable and Constructible

**Proposal.** Delete both bounds from Strat, the standard library, the
compiler and the tools. Keep the [local construction rules](reflection-bounds-plan.md)
for supplied values. Use ordinary reflection arms, checked construction
and codec errors. Add no replacement bound, implicit recursive constraint,
type registry or compiler knowledge of codecs.

This changes the guarantee at a call site. Today an unsupported field
can reject a whole type during checking. Under this proposal a codec can
fail when it reaches that field. A successful encoding does not promise
that a decoder can reconstruct the value.

## Decisions to approve

1. **Inspection is partial.** An unconstrained `reflect T` must cover the
   existing fallback shape with `_`. A function or foreign type can reach
   that arm. Keep the existing exhaustiveness checks for concrete shapes
   and finite numeric type sets.
2. **Construction remains checked.** Reject statically known invalid
   constructions. For a generic target whose declaration is unknown,
   an ineligible instantiation yields `None` before any initializer runs.
   The checker must still establish ownership, typing and effects for
   every admitted substitution.
3. **Codecs traverse values.** An empty list of callbacks, an absent
   optional callback and an inactive callback variant require no callback
   encoding. Reaching a callback returns an error. Never omit a field,
   invent a value or encode failure as an empty byte list.
4. **Binary encoding becomes fallible.** Preserve the bytes of every
   previously supported value. A failed encoding cannot supply bytes to a
   database write, cache key, symbol or browser command.

The alternative of retaining a compile-time rejection for every unsupported
component would require a recursive eligibility check even for components
the program never visits. That would preserve the machinery being removed.

## Behavior to pin down first

| Case | Required result |
|---|---|
| Inspect a record containing a callback | Field names and count are available. Recursing into the callback selects the fallback. |
| Construct a record from a supplied callback | The callback is stored and callable. An escaping borrow is rejected. |
| Encode an empty list of callbacks | The ordinary empty-list representation. Encoding a nonempty one returns an error. |
| Encode a sum whose inactive variant has a callback | Only the active payload is visited. Decoding the supported variant succeeds if its construction domain is eligible. |
| Encode a record with a proof field | Encode the runtime fields as today. A generic decoder cannot invent the proof field. |
| Construct a generic target with a proof field or specification-only invariant | Return `None` without executing the initializer. A concrete invalid construction still reports `InvalidReflection`. |
| Construct a candidate that fails a runtime invariant | Evaluate the initializer once, reject the candidate and drop its owned parts. |
| Construct an outer record from an existing value with a proof field | Accept the supplied value. Do not recursively inspect it for construction eligibility. |
| Decode a view or return a mutable borrow as an owned value | Reject during checking, before specialization. |
| Encode a signed integer through a generic function | Every width uses its ordinary representation without an extra reflection bound. |

The sum rule for construction still covers the entire reflected domain.
A proof field in any included variant prevents reflected construction.
A restricted variant union can exclude that variant. A runtime tag guard
cannot change the static domain.

## Compiler work

### Reflection and ownership

In the [reflection checker](../strat/type_checker/reflection.strat), remove
the `Decomposable` exception in shape enumeration and the propagation of
both bounds to reflected members. Reuse `ReflectionShape.Other` and the
existing wildcard. Keep collection arity, variant guards, arm-local
refinements and `Comparable` on map keys and set elements.

Require evidence of an owned target for generic construction. Start with
the existing `Storable` guarantee for an otherwise unknown type parameter.
Apply it to generic decoders that produce independent values. Keep
unconstrained inspection and encoding available on borrowed inputs.
A known record can still be built from a supplied non-storable callback
when the ordinary lifetime rules permit it.

Prove the ownership facts needed for recursive decoding before migrating
the codecs. Check each reflected runtime field, selected payload, base,
tuple member, array element and supported collection argument against
[the existing property rules](../strat/type_properties/root.strat).
Propagate `Storable` only where the enclosing guarantee entails it. A
phantom type argument need not be storable. A storable function remains
unsupported by the codec. Test both facts. If a projection lacks evidence,
fix the projection or reject that operation during checking. Never infer
ownership merely from the arm after stripping a view.

### Checked construction

Keep one immediate eligibility predicate for the target declaration.
Move it out of [recursive bound checking](../strat/type_checker/constraints.strat)
so the checker and [specialization](../strat/specialization/root.strat)
can both use it without a dependency back to the frontend.

Check a known target immediately. Keep a generic `CheckedConstruct` in
Core until substitution identifies its target. Missing declarations are
loading errors. Keep the existing array prefix cleanup and runtime checks
for eligible targets.

- In [specialization](../strat/specialization/root.strat), construct the
  typed `Option.None` directly for an ineligible instantiation before
  expanding its initializer. Preserve the original expression origin.
  Use the same decision in constant evaluation. In [instantiation](../strat/specialization/instantiation.strat)
  and [proof call edges](../strat/prover/call_edges.strat), retain the
  target dependency but skip the invariant call for a known rejection.
  A generic target may still require that call after substitution.
  `invariant_check` already defers parameters and distinguishes
  specification invariants. Also check proof fields, which can coexist
  with a runtime predicate.
- In [verification](../strat/prover/lowering/verify.strat) and
  [pre-specialization MIR](../strat/mir/builder.strat), split control flow
  before `Base` or `ForFields` when eligibility is unknown. The rejected
  edge returns `None` with the incoming state. Only the eligible edge
  evaluates the initializer. Keep zero iterations possible for a field
  loop. Join all continuing paths, including the rejected edge when the
  initializer always returns early. Apply the same rule to
  [size-change analysis](../strat/prover/size_change.strat).
- At the join, a write or move on one path cannot establish definite
  initialization on both. Retain possible moves and loans. Charge costs
  and apply mutations only on paths that execute them. Assume the
  invariant only for a successful result. Check the eligible path even
  if all currently known instantiations reject construction.

Test both initializer forms with a counter, an early return and a move.
A specification-only invariant skips the counter increment. A failing
runtime invariant preserves it. A caller must not prove an unconditional
increment or treat subsequent code as unreachable. Check that a type with
both a proof field and a runtime predicate schedules no predicate on the
rejected path. Keep the [Core form](../strat/CORE_SYNTAX.md) unchanged.
If it cannot represent the decision, stop for Core review with a minimal
example and the affected consumer.

### Establish rank facts before removing the bounds

**Decision.** A generic signature alone cannot establish the origin of
a returned value or an argument passed to a callback. This is already
true for unbounded parameters. Reflection can produce a fresh list.
Removing the two bounds broadens the problem.

Start with the existing [reflected list regression](../integration-tests/prover/termination/prover.termination-a_generic_function_that_reflects_its_type_can_return_a_larger_value_than_its_argument.strat).
Add a helper that passes a freshly constructed value to a callback,
then repeat both cases through a forwarding function in another module.
Keep the [named callback](../integration-tests/prover/termination/recursive_function_passed_as_callback_to_generic_list_helper_proves.strat)
and [lambda](../integration-tests/prover/termination/recursive_lambda_passed_to_generic_list_helper_proves.strat)
proofs for traversal of actual children.

1. Disable the two signature-only inferences in a development build.
   Inventory the proofs that lose a decrease. Keep the negative cases
   rejected and preserve the positive claims. Do this before changing
   codec signatures so failures have a single cause.
2. Use [occurrence classification](../strat/prover/occurrences.strat)
   only to identify candidate inputs. Establish the rank relation from
   checked Core using the existing size-change analysis. Track each
   direct result, projected result with its variant guard, and callback
   argument position separately. A strict relation requires a proper
   subvalue on every relevant path. A forwarded whole input permits
   equality. Preserve alternative sources across branches. A fresh
   value, unknown origin or invalidating write loses that inference.
3. Follow direct calls with their substitutions and compose only
   established relations. A local scan for `reflect` misses wrappers.
   For an unknown indirect call, unavailable implementation or unresolved
   recursive relation, infer nothing unless a verified contract suffices.
   Start recursive groups with no assumed facts. Never justify a
   termination proof with the relation that proof is establishing.
4. Require this evidence in both
   [`emit_parametric_rank_axioms`](../strat/prover/lowering/contracts.strat)
   and [`list_function_argument_alternatives`](../strat/prover/size_change.strat).
   Without evidence, emit no rank axiom or size relation. Keep the
   call site and every possible recursive path in the graph, even when
   a path carries no size relation. Retain explicit measures and
   independently verified postconditions.
   Where the conservative rule loses a valid proof, supply the missing
   evidence at the helper or caller. Do not restore a blanket assumption.

Keep this analysis in the prover. Use the existing proof input traversal
to request bodies before verification. Record a direct
[`ProofBody` dependency](../strat/DEPENDENCIES.md#propagation) from the
consuming proof to **every** implementation used, including transitive
helpers. Body invalidation follows that edge directly. A dependency on
the first wrapper alone is insufficient. Record contract dependencies
for facts justified by contract. Keep source interfaces stable and avoid
a second persistent summary until measurements justify it.

Change a helper body from forwarding to manufacturing a value while
leaving its signature and wrapper unchanged. Verify that the caller loses
the decrease on an incremental check and regains it after reverting.
Repeat for a callback. Check clean, reloaded and incremental results.
Require these tests and existing compiler and library termination proofs
to pass before deleting either exclusion.

### Construction invalidation

Record dependencies when specialization chooses either outcome. Edit a
nested field from data to a callback, add and remove a proof field, and
change a runtime invariant to a specification-only one. Check that
wrapping an existing component remains valid while decoding it changes
behavior. Compare clean and incremental checks in both edit directions.

## Codec and caller migration

### Binary

Keep the public names `binary.encode`, `binary.write_value`,
`binary.write_list`, `binary.write_optional` and `binary.write_map`.
Like JSON and TOML, [binary](../standard/binary.strat) reports encoding
failure in its result. The final signature of `encode[T]` returns
`Result[List[UInt8], EncodeError]`. The four generic writers return
`Result[Unit, EncodeError]`. The `try_*` names exist only during bootstrap.

Use one traversal. Keep primitive writes infallible. Preserve the byte-list
fast path, tag indices, field order and existing length prefixes.
Each public generic writer saves the initial encoder length before
writing anything. A shared rollback operation truncates to that length
on error. Internal recursive writes propagate the first failure without
starting another public transaction. Include the failing component in
the error.

Test each public writer directly against an encoder with existing bytes.
Fail after a record field, a list length, an optional tag and a map key.
Assert exact preservation of the original prefix and a successful
subsequent write. Also test a nested failure after earlier siblings
have succeeded.

Reuse the existing decoder result. An unsupported shape reports a decode
error. A failed `construct` means the value could not be constructed.
Replace the current claim that every `None` means an invariant failed.
Keep malformed input, trailing bytes and progress checks distinct.
Do not promise to rewind a decoder after failure.

### Tree codecs and public wrappers

Use the first-error path already present in
[`TreeWriter`](../standard/serialization.strat) and preserve reader paths.
In `write_map`, handle `Err(error)` from `key_writer.finish()` separately
from a successfully encoded but non-scalar key. The current combined arm
already fails the outer sink but loses the cause. Forward the original
error with map-key context, preserve any earlier failure, and stop before
writing a substitute key or its value. Test both failures and confirm
that `finish()` never returns a partial tree. Exercise
[JSON](../standard/json.strat), [TOML](../standard/toml.strat), HTTP,
JWT, browser batches and [browser persistence](../standard/system/browser.strat).
A failed batch must never be submitted. Preserve existing result types
where they already express failure. Audit callbacks, function values and
tooling as well as direct calls.

### Compiler storage and identities

- [Database rows](../strat/database/tables.strat) retain the ownership
  requirements of the store. Encode before `kv.put`. Propagate an error
  through the transaction so no partial update commits. Distinguish an
  unsupported schema from corrupt input. Test a failed write over an
  existing row and verify that the previous row is unchanged.
- [Interface comparison](../strat/pipeline/frontend.strat) must distinguish
  absent interfaces from failed encoding. Two errors must never count as
  equal interfaces. Stop publication on failure.
- Keep small fixed formats infallible. In [module path keys](../strat/core/identity.strat),
  write the existing list count followed by each text component using
  primitive writers. Compare the exact bytes and derived IDs across releases.
- For compiler-owned, closed types used only to derive symbols or digests,
  an unsupported component is a compiler defect. Use `can panic` and
  `.expect(...)` at the narrowest derivation boundary. Reuse the generic
  encoder for [routine names](../strat/backend/callables/callee.strat),
  [instance symbols](../strat/backend/callables/root.strat) and
  [linker slots](../strat/backend/linker/resolution.strat). Propagate the
  capability explicitly where required. If a caller must stay pure, move
  encoding to a fallible or panic-capable caller and pass the derived
  identity. Do not hand-code a second serialization of compiler IR.
- For storage, archives, caches and external data, propagate `Result`
  through the existing error channel. This includes
  [object fragments](../strat/backend/object/root.strat),
  [grant encoding](../strat/pipeline/frontend_database.strat) and
  [dependency changes](../strat/database/sync.strat). Classify each use
  by its destination. Never hash a prefix, substitute a digest or panic
  on an unsupported user value. Test representative compiler values,
  including nested types and specialization arguments.
- [Plain variant enumeration](../strat/support/variants.strat) already
  declares `can panic`. After selecting a zero-runtime-field variant,
  require construction to succeed or report the violated compiler
  invariant. Test that proof fields cannot silently shrink a compiler
  enumeration. Continue excluding payload variants intentionally.
  Migrate `strat-lint` reporting through its existing error path.

## Bootstrap and deletion order

Keep the implementation together except where the released compiler must
first learn an API used by the checkout. The installed release supplies
its own standard library. Changing `binary.encode` in place would make the
same compiler source expect both a byte list and a result.

1. **Publish the fallible signatures.** Introduce temporary
   `try_encode`, `try_write_value`, `try_write_list`, `try_write_optional`
   and `try_write_map` under today's bounds. Return `Ok` around the
   existing bounded implementation. Keep one traversal. Include the generic
   construction and proof changes that are compatible with existing
   callers. Verify bootstrap and release this version before compiler
   code calls the new entry points.
2. **Migrate callers and release unbounded codecs.** Move all compiler
   writers to the released fallible signatures. Keep the annotations
   required by the bootstrap library in compiler source during this step.
   Give the original names their final fallible signatures and the
   single traversal with fallback errors. Reverse the temporary adapters
   so `try_*` delegates to those names. Keep the compiler on `try_*` for
   both builds. Migrate standard-library clients to the final names.
   Move decoders to ownership-based signatures. Shared compiler source must satisfy both
   library versions. Build and prove both stages before releasing this
   version. Keep the old bound names available until this release can
   compile compiler source that omits them.
3. **Delete the bounds.** The preceding release now provides the final
   names and signatures. Switch the compiler to them and delete every
   temporary adapter in the same change. Remove the last compiler
   annotations, both [bound variants](../strat/support/language.strat),
   [builtin registrations](../strat/standard_library/well_known.strat),
   implications, recursive constraint branches, reflection propagation
   and prover exceptions. Keep the field enumeration used for homogeneous
   field typing. Remove the redundant arm metadata if no consumer remains.
   Bump the database format version because removing variants changes
   serialized bound tags. Rebuild the precompiled standard database.

Before each release, build a small compiler client against both libraries.
Exercise one generic row write, one generic row read and one definition
key. Combine stages if the same source passes both builds without aliases
or duplicate implementations.

## Completion criteria

- No production declaration, builtin, compatibility alias or hidden
  recursive eligibility check remains for either bound. Both names are
  available to ordinary user declarations.
- Replace each retired test claim explicitly. Keep unsupported-shape,
  invariant, proof-field, ownership and exhaustiveness coverage at the
  layer that now enforces it. Add focused tests for the cases above.
- Update the [guide](../GUIDE.md#reflection-and-codecs), examples, stubs
  and tools. Include a migration example for callers of `binary.encode`
  and for a generic decoder returning an owned value. Remove the old
  eligibility section of the local construction design when its policy
  changes.
- Run focused package, codec, documentation and incremental tests locally.
  Require CI to pass the released bootstrap, self-hosted compiler, proofs,
  integration tests, tools and browser checks at each release boundary.
