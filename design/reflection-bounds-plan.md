# Local checks for reflected construction

A reflected initializer supplies a value of the declared component type.
The compiler checks whether the enclosing value can be built from those
components. Reflection on an unconstrained type covers the remaining
shapes with a fallback arm.

For example, a record initializer can supply a callback directly. A binary
decoder cannot recover that callback from bytes. Likewise, a record with
a proof field can be supplied as an existing value even though constructing
that record from its runtime fields alone would omit the proof field.

## Checking the target

The [reflection checker](../strat/type_checker/reflection.strat) checks
the target and its member domain before checking the initializer.
The checker and specialization share the [immediate declaration
check](../strat/type_properties/root.strat).

| Target | Evidence required |
|---|---|
| Record or refinement | No proof fields or specification-only invariant on the target. A failed runtime invariant yields `None`. |
| Sum | The same check covers every variant in the reflected domain. An explicit variant union restricts the domain. A runtime index guard leaves it unchanged. |
| Concrete tuple or array | The initializer supplies each element with its declared type and ownership. |
| Generic target | `Storable` rules out a borrowed target. An ineligible declaration produces `None` before any initializer runs. |

The prover and ownership checker join the skipped and initialized paths
when eligibility depends on substitution. A branch that constructs a
candidate can return early. The skipped branch still reaches the expression
that follows the construction. Only the eligible path can run a runtime
invariant.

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

The [binary codec](../standard/binary.strat) and
[tree codecs](../standard/serialization.strat) fail when traversal reaches
an unsupported value. An inactive callback variant does not prevent
encoding the selected variant. The binary encoder rolls back a failed
public write to its initial byte count. The tree writer retains the
first failure until the caller finishes the tree.

[Database writes](../strat/database/tables.strat) encode a row before
publishing it. An encoding failure aborts the transaction. Compiler
identities use stable field and tag encodings. A failed encoding must
never yield an identity for a partial byte sequence.

## Termination

A reflected function can manufacture a value of its type parameter.
The prover checks how a generic callee and the helpers it instantiates
use the parameter before deriving rank bounds from input positions.
It withholds that inference when reflection can supply a fresh value.
The proofs of recursive callers depend on the bodies used in this
analysis. An edit to a forwarding helper can invalidate a proof even
when the helper's signature stays the same.
