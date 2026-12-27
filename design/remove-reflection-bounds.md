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
Core until substitution identifies its target. For an ineligible generic
instantiation, produce the ordinary typed `Option.None` for that expression
before expanding the initializer. Preserve its origin and target dependency.
Do not create a candidate, execute effects or call an invariant in this
case. A missing declaration is a loading error, never evidence of
ineligibility. Keep the successful path, array prefix cleanup and runtime
checks from the local construction change.

Verify the same behavior in constant evaluation, MIR, ownership and the
prover. An abstract proof must account for a skipped initializer and may
assume the target invariant only on success. Test an initializer that
mutates a counter and one that can return early. Check that a failed
construction leaves the counter unchanged when the declaration itself
prevents construction. Keep the [Core form](../strat/CORE_SYNTAX.md)
unchanged. If it cannot represent this behavior, stop for the required
Core review with a minimal example.

### Proofs and invalidation

Audit [parametric input and return reasoning](../strat/prover/occurrences.strat)
and [size change](../strat/prover/size_change.strat) before deleting the
two exclusions. A function can use reflection to manufacture a fresh
value of its parameter type. Its result need not come from an input.
Test that a reflected constructor cannot justify a false decrease, including
through a helper or callback. Keep positive proofs of recursive codecs
that consume input or descend through a valid structural measure.

Record dependencies when specialization chooses either outcome. Edit a
nested field from data to a callback, add and remove a proof field, and
change a runtime invariant to a specification-only one. Compare clean,
reloaded and incremental results in both directions. Check that wrapping
an existing component remains valid while decoding it changes behavior.

## Codec and caller migration

### Binary

In [standard.binary](../standard/binary.strat), give the generic writer
one fallible implementation. Use `try_encode[T](value: T)` returning
`Result[List[UInt8], EncodeError]` and `try_write_value[T]` returning
`Result[Unit, EncodeError]`. Migrate the generic list, optional and map
writers consistently. Keep primitive writes infallible. Preserve the
byte-list fast path, tag indices, field order and existing length prefixes.

A public write into an existing encoder must preserve the bytes present
at entry on failure. Save the initial length and truncate back to it at
the outer write boundary. Recursive writes propagate the first failure.
Include the failing component in the error. Test failure after a prefix
and a successful subsequent write to the same encoder.

Reuse the existing decoder result. An unsupported shape reports a decode
error. A failed `construct` means the value could not be constructed.
Replace the current claim that every `None` means an invariant failed.
Keep malformed input, trailing bytes and progress checks distinct.
Do not promise to rewind a decoder after failure.

### Tree codecs and public wrappers

Use the first-error path already present in
[`TreeWriter`](../standard/serialization.strat) and preserve reader paths.
Ensure a failed child cannot leave a successful partial tree. Exercise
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
- Audit [definition keys](../strat/core/identity.strat), backend symbols,
  proof inputs, object caches and installed archives. Use existing typed
  primitive writers for fixed formats where possible. Propagate failure
  through fallible boundaries. Never hash a prefix or substitute a
  default digest. Compare representative keys and bytes across releases.
- Migrate [variant enumeration](../strat/support/variants.strat) and
  `strat-lint` reporting. Check that expected compiler variants cannot
  silently disappear after a failed construction.

## Bootstrap and deletion order

Keep the implementation together except where the released compiler must
first learn an API used by the checkout. The installed release supplies
its own standard library. Changing `binary.encode` in place would make the
same compiler source expect both a byte list and a result.

1. **Publish the fallible signatures.** Introduce the final `try_*` entry
   points under today's bounds. They can return `Ok` around the existing
   bounded implementation. Keep one traversal. Include the generic
   construction and proof changes that are compatible with existing
   callers. Verify bootstrap and release this version before compiler
   code calls the new entry points.
2. **Migrate callers and release unbounded codecs.** Move all compiler
   writers to the released fallible signatures. Keep the annotations
   required by the bootstrap library in compiler source during this step.
   Make the checkout's fallible writers perform the traversal, add fallback
   errors and remove the superseded infallible generic API. Move decoders
   to ownership-based signatures. Shared compiler source must satisfy both
   library versions. Build and prove both stages before releasing this
   version. Keep the old bound names available until this release can
   compile compiler source that omits them.
3. **Delete the bounds.** Build with the preceding release. Remove the
   last compiler annotations, both [bound variants](../strat/support/language.strat),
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
