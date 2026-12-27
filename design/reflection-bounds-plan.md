# Local checks for reflected construction

One implementation PR should make this rule hold throughout the compiler.

**A well-typed initializer supplies a value for its component. It need not
prove that a decoder could reconstruct that value from its runtime fields.**

The checker, specialization, ownership checks and regression tests belong
together. Broadening the checker alone would admit programs that the
current array lowering cannot implement. The work below describes the
order of implementation inside one PR. Each step uses the same Core forms.

## Observable change

The compiler accepts `ordinary` today. It rejects `reflected` because
`fn()` does not satisfy `Constructible`. Both functions should be valid.

```text
type Handler(callback: fn())

fn ordinary() -> Handler {
  Handler(callback: fn() {})
}

fn reflected() -> Option[Handler] {
  reflect Handler {
    Record(fields) => construct Handler {
      for field in fields { field = fn() {} }
    }
  }
}
```

The callback comes from the initializer. A binary decoder has no such
source. Keep rejecting `binary.decode` for `Handler` during type checking.

Likewise, if `Tagged` has a proof field and `Outer` has a field of type
`Tagged`, a caller can supply an existing `Tagged` to construct `Outer`.
Constructing `Tagged` itself from runtime fields would omit the proof
field and must still fail.

## Implementation order

### 1. Share the immediate eligibility check

Factor the immediate declaration checks out of
[`constraints.components`](../strat/type_checker/constraints.strat).
Use them in both paths through the [reflection checker](../strat/type_checker/reflection.strat)
that check a base or member initializer. Keep recursive traversal in
`constraints.check` for explicit bounds. Keep component enumeration for
inferring a common field type.

- Preserve the dependency on the target declaration through
  `callees.require_types`. Record the shape and invariant dependencies
  that each decision consumes.
- For a record or refinement, check its own proof obligations and invariant
  classification. Reject proof fields and specification-only invariants.
  Check the immediate runtime invariant before exposing the result.
  A failed runtime check returns `None`.
- For a sum, check every variant in the reflected domain. A variant union
  restricts that domain. An `if variant.index == 0` guard inside a symbolic
  loop does not. Preserve the original tag indices.
- Check each initializer against the declared component type after
  substitution. Preserve the existing checks on the source of the members,
  declaration order and exactly-once initialization.

Report `InvalidReflection` at an ineligible concrete construction.
Keep `UnsatisfiedBound` for an unmet generic requirement or an explicit
recursive bound. A bad initializer still gets its ordinary type diagnostic.

### 2. Make array initialization independent of copying

[`Expansion.fill_array`](../strat/specialization/root.strat) currently
initializes arrays longer than 64 elements by filling every slot with the
first value and overwriting the remaining slots. The
[`ArrayFilled` intrinsic](../strat/core/intrinsics.strat) requires
`Copyable`. A callback cannot satisfy that requirement.

Keep short-array expansion and the existing loop representation for long
arrays. Initialize each destination once in index order. Track the
initialized prefix so an early exit drops exactly the values already
produced. An empty array evaluates no initializer. Never expose a partial
array, invent a placeholder value or require `Copyable` based on length.
Keep `ArrayFilled` for operations that explicitly request copies.

Use the existing [Core construction forms](../strat/CORE_SYNTAX.md)
`CheckedConstruct`, `ForFields` and `Base`. Verify that MIR and the backend
can express initialization and cleanup before enabling the relaxed rule
for arrays. If a representation change proves necessary, present the
smallest failing program and the consumer obligation for Core review.
The unrolling threshold must remain unobservable.

### 3. Establish ownership before relaxing generic construction

Check the generic body for every permitted substitution. Distinguish the
original construction target from the type used to choose a reflection
arm. [Specialization](../strat/specialization/root.strat) strips views
in `Expansion.reflect` and strips `mut` in `Expansion.bind`. Audit both
uses before relying on the reflected type to check an initializer.

| Target | Evidence required |
|---|---|
| Concrete type, including a named type with arguments | The immediate declaration is eligible and every initializer supplies the required type and ownership. |
| Generic record, sum or refinement | Retain `Constructible` when the arm cannot rule out proof fields or specification-only invariants. |
| Generic tuple or array | The shape excludes declaration-level proof fields and invariants. Separately establish that the target is owned and that element modes and lifetimes are preserved. |
| A view of a tuple or array | Reject construction of the view even when reflection selects the underlying tuple or array arm. |

Use the existing reflection bindings to distinguish tuple fields from
record fields. Scope the distinction to the selected arm. Never grant a
recursive bound to an element merely because the outer shape permits
construction. If the checker cannot establish ownership for a generic
case, retain its existing requirement. Do not defer rejection to
specialization.

### 4. Remove redundant bounds and update the guide

In the [reflection examples](../GUIDE.md#reflection-and-codecs), remove
`Decomposable` from `describe` and `Constructible` from `parse_word`.
Their fallback arms already cover unsupported shapes. Recheck
`parse_all` against the ownership rule above. Remove its bound only if
the generic construction is valid for every admitted type.

Audit callers with the same distinction. Keep bounds used for exhaustive
traversal, recursive codec calls and public guarantees. Preserve the
`Comparable` requirement on map keys and set elements. Build the compiler
with the installed release throughout the change.

## Acceptance criteria

Each row states a separate regression claim. Preserve the existing
[construction](../strat/pipeline/construction.tests.strat),
[reflection](../strat/pipeline/reflection.tests.strat) and
[codec](../integration-tests/interface/codecs/) coverage.

| Case | Expected observation |
|---|---|
| Construct a record with a supplied callback | Calling the stored callback returns the supplied result. |
| Construct `Outer` from a valid `Tagged` | The supplied value is preserved. Direct reflected construction of `Tagged` fails. |
| A proof field occurs only in an excluded variant | A restricted union succeeds. The full sum fails even behind an index guard. |
| A refinement rejects its base at runtime | The result is `None`. A specification-only invariant prevents construction during checking. |
| Generic record construction without sufficient evidence | The checker reports `UnsatisfiedBound`. |
| A generic target admits a view of an array | The checker cannot accept it based on the array arm alone. |
| A tuple contains a mutable borrow | An owned referent cannot substitute for the borrow. |
| A callback captures a short-lived borrow | Ownership rejects an escaping result. |
| Empty array and arrays of 64 and 65 non-copyable elements | The initializer runs once per index in order. Both nonempty arrays preserve distinct values. |
| An initializer exits partway through a long array | Each initialized value is dropped once. No later initializer runs. |
| Explicit recursive bounds on `Handler` or `Outer` | Unsupported components still fail the corresponding codec requirement. |
| Add a proof field to `Tagged` | Recursive eligibility changes. Wrapping an existing `Tagged` remains valid. |
| Add a proof field or specification-only invariant to `Outer` | An unchanged reflected constructor is invalidated and rejected. |

Use focused integration programs for observable behavior. Test lowering
and cleanup in the owning compiler package. Check dependency changes in
[the frontend database tests](../strat/pipeline/frontend_database.tests.strat)
and compare incremental results with clean checks in both edit directions.
Run the affected package tests, selected integration tests, incremental
suite and guide examples. Leave full bootstrap and proofs to CI.

## Scope boundary

Keep `Decomposable`, `Constructible` and their implication in this PR.
Keep the signatures and wire formats of [binary](../standard/binary.strat)
and [tree codecs](../standard/serialization.strat). Unsupported
[database rows](../strat/database/tables.strat) must still fail during
checking.

Removing either bound requires a separate language decision about when
unsupported types fail. In particular, an empty list of callbacks and a
sum with an inactive callback variant can traverse successfully even
though their types fail recursive eligibility. A streaming encoder may
also have emitted a prefix before encountering an unsupported value.
Settle those semantics before changing any codec contract.

Numeric type sets present an independent question. Every signed integer
width supports binary encoding, but `T: SignedInteger` alone does not
currently permit `binary.encode(value)`. Keep that implication change
outside this PR. It would change which generic calls type-check even in
programs that never use reflected construction.
