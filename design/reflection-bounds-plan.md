# Local checks for reflected construction

A reflected initializer supplies a value of the declared component type.
The compiler checks whether the enclosing value can be built from those
components. It checks recursive eligibility only when a declaration asks
for a recursive bound.

For example, a record initializer can supply a callback directly. A binary
decoder cannot recover that callback from bytes. Likewise, a record with
a proof field can be supplied as an existing value even though constructing
that record from its runtime fields alone would omit the proof field.

## Checking the target

The [reflection checker](../strat/type_checker/reflection.strat) checks
the target and its member domain before checking the initializer.
The [constraint checker](../strat/type_checker/constraints.strat) shares
the immediate declaration check with `Constructible`.

| Target | Evidence required |
|---|---|
| Record or refinement | No proof fields or specification-only invariant on the target. A failed runtime invariant yields `None`. |
| Sum | The same check covers every variant in the reflected domain. An explicit variant union restricts the domain. A runtime index guard leaves it unchanged. |
| Concrete tuple or array | The initializer supplies each element with its declared type and ownership. |
| Generic record, sum or refinement | `Constructible` guarantees that each instantiation admits runtime construction. |
| Generic tuple or array | Either `Constructible` or `Storable` suffices. The arm establishes the outer shape and the bound rules out a borrowed target. |

A reflection arm can inspect the referent of a view. That fact alone
cannot justify constructing the view. A field read can likewise reborrow
a mutable field. Its initializer must supply the declared mutable borrow.
[Specialization](../strat/specialization/root.strat) preserves this
distinction when binding the field type.

## Array lifetime

Short arrays use one initializer per position. Long arrays use a loop
to keep generated code bounded. Both paths evaluate the initializer
exactly once per element in index order. An empty array evaluates none.

The loop reserves temporary storage for the full length. Each successful
push transfers one element and advances the initialized length. On early
return, ordinary storage cleanup drops the initialized prefix. On success,
the compiler transfers the elements to the array, clears the source length
and releases the buffer. The transfer is internal to the compiler. Source
programs cannot request it with an arbitrary length or element type.

The loop costs one temporary allocation and a transfer of the initialized
elements. It supports non-copyable values without duplicating element zero.
The [pipeline tests](../strat/pipeline/construction.tests.strat) check for
live allocations on both exits. [Runtime tests](../integration-tests/codegen/reflection_bounds/)
exercise the unrolling boundary and constant evaluation.

## Codec boundary

`Decomposable` and `Constructible` still propagate to reflected components.
The [binary codec](../standard/binary.strat) and
[tree codecs](../standard/serialization.strat) can rely on these guarantees
for recursive calls. Unsupported [database rows](../strat/database/tables.strat)
still fail during checking.

Retiring either bound would require a decision about unsupported types.
An empty list of callbacks and a sum with an inactive callback variant
can traverse successfully even though their types fail recursive eligibility.
A streaming encoder may also have emitted a prefix before reaching an
unsupported value. Local construction changes neither policy nor wire format.
