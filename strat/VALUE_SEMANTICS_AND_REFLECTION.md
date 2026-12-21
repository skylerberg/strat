# Value semantics and structural reflection

This plan separates the work in [PR #3227](https://github.com/skylerberg/strat/pull/3227)
from the language changes that follow it. The examples show proposed syntax.
The [guide](../GUIDE.md) describes the shipped language.

## 1. Finish closed operations in #3227

The frontend resolves names and checks applicability. Core preserves the
result. Ordinary direct calls carry a definition ID and type arguments.
Language operations carry the operation and operand type. Capability calls
carry the capability, slot and instantiation. Indirect calls through function
values remain indirect.

A bound grants permission to use an operation. Only a use creates a dependency.
Specialization substitutes concrete arguments and instantiates the semantics
already in Core. A later pass must be runnable with the relevant Core definitions
and its explicit inputs. It must never invoke resolution or inference, reconstruct
frontend tables, look up methods by spelling, or search for implementations.

### Preserve namespaces

- Key a member by owner and selector, including generic extensions and archived
  prelude declarations. Resolve qualified names immediately. For a dot call,
  use the receiver's static type or bounds as soon as inference determines them.
- Keep `absolute`, `is_negative`, `sign` and `sum` on both floating-point and
  integer types. Preserve ordinary methods such as `Suite.hash()` and
  `Field.equal(first, second)`. An ordinary method does not redefine an operator.
- Check nominal, refined, generic and qualified receivers. If the type leaves
  two unrelated namespaces genuinely indistinguishable, decide the rule for
  explicit qualification. Declaration order must never select the callee.
- Remove global name restrictions, candidate lists, synthetic operation IDs
  and dependencies on unselected declarations. Check the standard library
  for other renames introduced solely to satisfy those restrictions.

### Separate absence from residency

Resolution establishes whether a declaration exists. An absent entry in the
loaded signature map establishes only that a signature is unavailable locally.
Once a caller identifies an exact dependency, the existing pipeline can load
it and resume checking. Report a missing declaration only after an authoritative
namespace lookup. A missing stored signature for a known checked definition
is a database error.

Audit interpolation, indexing and mutation, collection literals, constructors,
constants, generic instantiation, capabilities and ordinary calls. Check cold,
warm, edited and precompiled packages. Compare selected definition IDs,
diagnostics and recorded edges. Include the integer interpolation smoke test
and an edit that leaves the declaration of `Deque.at` unchanged. An unrelated
member or provider edit must not invalidate the caller. An edit that actually
changes a binding must invalidate it.

### Give types an explicit value model

Opacity controls visibility. Storage layout alone cannot tell us whether a
cache, insertion order, scale or internal partition contributes to a value.
A type may declare its logical value explicitly. The frontend resolves the
model once. Keep the declaration closed to third-party implementations.

The current design under evaluation uses a pure proof projection and ordinary
functions for efficient operations. A possible declaration clause is
`value project equal same compare order encoding words hash accumulate`.
The keywords and the representation of the optional operations remain
provisional. Keep the smallest representation that ties the algorithms to
one model. A list of independently selected methods would defeat the design.
There must be no compiler registry keyed by standard library type names.

| Type | Observable semantics to preserve |
|---|---|
| BigInteger | Mathematical integer order, including negative and multi-limb values |
| Decimal | Numerical identity across scales and numerical ordering for both signs |
| Deque | Elements in logical sequence order, independent of the front/back split |
| Map and Set | Extensional equality independent of insertion order, buckets and capacity |
| Regex | Pattern identity independent of compiled instructions |
| RsaPublicKey | Modulus and exponent independent of cached arithmetic data |
| String, Path, BitSet, sorted collections | Audit canonical representation, byte packing, field order, cost and existing proof contracts |

Preserve operation availability. Equality alone does not confer hashing or
ordering. Compare the cost of the actual algorithm with its existing guarantees.
A proof projection must not require allocating its mathematical value at run
time. Check nested values, generic calls, constants, compiled code and map keys.

The verifier must establish the following obligations before clients rely on
the corresponding laws.

- Equality agrees with equality of projected values. Use logical equality for
  elements of sequences and entries of finite maps.
- Ordering is total and transitive. A tie coincides with equality. Preserve
  the specified order, including the numerical order of negative values.
- Canonical encoding agrees with equality in both directions and is prefix-free
  within a type. Hashing from a given state agrees with accumulating those
  words. Equal hash states do not imply equal values.
- Algorithm signatures, effects, preconditions, generic requirements and
  termination permit every admitted call. Include the actual proof dependencies.
  A proof of an algorithm cannot assume the law it is establishing.

Reject unsupported or unproved cases. Never turn a missing proof into an
axiom. Add negative examples with an inconsistent comparator, encoding or
hash. Verify that modifying an algorithm invalidates the affected proofs.

### Retain structural codecs through this PR

Keep binary and tree codecs and the current generated bodies temporarily.
Keep custom formats explicit. Preserve runtime invariant checks, permitted
variants, ownership, malformed-input errors, termination and progress.
Successful binary reads consume input. Tree reads cannot increase the
remaining work. Establish these facts from checked contracts. Check that
decoding an inverted Span fails and that real Core bodies round-trip.

Finish the bootstrap, smoke test, compiler and library proofs, integration
tests and tool checks before merging. The separate migration of strat-lint
must not reintroduce frontend tables. Do not begin reflection in this PR.

## 2. Give collections language semantics

After #3227, move List, Map and Set into the language. Their logical models
are a sequence, a finite mapping and a finite set. Define literals, iteration,
indexing, equality, ownership and verification against those models. Keep
allocation, storage growth, hashing strategies and other concrete algorithms
in ordinary library code where possible. Preserve costs and observable
iteration guarantees. Remove superseded special cases and value declarations
once the language supplies the same semantics.

## 3. Introduce typed structural reflection

Use `reflect T` for structural case analysis. It is deliberately narrower
than general compile-time execution. It cannot synthesize declarations,
identifiers or arbitrary source. The following fragment illustrates the
proposed binding rules. A complete encoder must handle every admitted shape.

```text
reflect T {
  Bool => mut sink.bool(value)
  Int64 => mut sink.int64(value)
  String => mut sink.string(value)
  List[Element] => {
    mut sink.length(value.length())
    for element in value {
      encode(element, mut sink)
    }
  }
  Record(fields) => {
    for field in fields {
      encode(field.get(value), mut sink)
    }
  }
  Sum(variants) => {
    for variant in variants {
      if variant.matches(value) {
        mut sink.tag(variant.index)
        for field in variant.fields {
          encode(field.get(value), mut sink)
        }
      }
    }
  }
}
```

### Typing and execution

1. Resolve the subject as a type. Check that arms cover all shapes allowed
   by its bounds. Diagnose overlapping or impossible arms. Check the result
   type, effects and ownership of each reachable arm.
2. Refine the subject in each arm. In the Bool arm the value has type Bool.
   In the List arm the element type is in scope. Iteration over list elements
   remains an ordinary runtime loop.
3. Bind typed structural information in the record and sum arms. Each field
   has a declaration index, name, type and typed projection. A field iteration
   checks the body for each field type. It does not coerce heterogeneous
   fields into a common runtime type. Borrowing a field preserves the place,
   lifetime and access rights of the original value.
4. Distinguish the set of variants from the active variant. Variant names
   and indices are static. The discriminant of a runtime value determines
   which payload may be accessed. A variant union permits only its declared
   subset and preserves the parent sum's tag numbers.
5. Preserve resolved binders and typed operations in Core. Specialization
   substitutes the type arguments, selects the arm and expands field traversal
   using Core shape information. MIR receives ordinary projections, branches,
   calls and constructors. No runtime type descriptors or frontend callbacks
   are required. The evaluator and generated code must agree.
6. Record the actual shape, field names or indices consumed and the ordinary
   callees reached. A reflected name change can affect JSON while a private
   method edit cannot. Do not expand every member of the reflected type.
7. Check generic bodies under their declared constraints. Specify how field
   requirements are discharged for recursive shapes. Prove termination of
   both specialization and runtime recursion. A recursive field creates a
   recursive call, never unbounded compile-time expansion.

### Checked construction

Decoding needs a typed dual of field projection. The spelling below is
provisional. The semantic requirement is checked construction with a
fallible exit.

```text
Record(fields) => {
  construct T {
    for field in fields {
      field = decode[field.Type](mut source)?
    }
  }
}
```

Each successful path initializes every required field exactly once. A sum
decoder selects one permitted variant before initializing its payload.
Reject unknown tags and invalid payloads. On failure release initialized
owned fields and prevent partially constructed values from escaping. Enforce
the same visibility, ownership and invariant rules as ordinary construction.
A decoded value cannot borrow temporary decoder storage. Proof fields
require proof evidence. Specification-only invariants cannot silently become
unchecked runtime conditions.

### Public representations

An opaque declaration can export a representation without exposing its
fields. A representation is independent of the proof projection in a
value model. For example, BigInteger uses signed magnitude for interchange
and an integer for its mathematical value.

```text
public opaque type BigInteger(negative: Bool, magnitude: List[UInt64])
  representation signed_magnitude restore from_signed_magnitude

reflect T {
  Representation[R](conversion) => write_value(conversion.project(value), sink: mut sink)
  ...
}
```

The projection accepts T by read and returns an owned R. The constructor
consumes R and returns Option[T]. Both functions are pure and total.
A public type cannot expose a private R. The representation clause fixes
the two definition IDs. The arm binds the instantiated result type of the
projection to R. A use of project or restore calls just that function.
A decoder must propagate rejection. A projection does not imply that
its result is smaller than the input, or that conversion is an inverse.
Neither property may be assumed by the prover.

## 4. Move serialization into libraries

Prove the design with binary encoding and decoding of the compiler's own
database, then JSON and TOML. Preserve the public entry points where possible.
Library functions choose field names, tags, integer formats, optional-field
handling and custom formats. Reflection supplies only typed decomposition
and construction. Preserve the existing wire format or explicitly version
and invalidate incompatible databases and archives.

[Intrinsic constraints](https://github.com/skylerberg/strat/pull/3237)
builds on the released reflection support. The draft
[library codecs](https://github.com/skylerberg/strat/pull/3232) removes
all four codec operations, their bounds, generated bodies and helper lookup.
The compiler uses ordinary binary library functions for persistence.

## Remaining checks

The generic codec bodies exercise the remaining reflection requirements.

- A generic record arm needs a distinct field type and a fresh set of locals
  for each iteration. Preserve the type parameter of the field and the owner
  of the borrowed place through specialization. A single substitution for
  the entire function cannot represent successive heterogeneous fields.
- An operation on a variant payload requires a discriminant check for that
  value. The index of a permitted variant remains its index in the full sum.
  A nullary variant contributes no fields.
- Static traversal expands one layer of a declaration. A recursive call may
  visit a field of the same type. Preserve the origin of the field type in
  instantiation analysis so a call that wraps it in a larger type still
  triggers the existing check for growing recursive instantiations.
- A binary record header can consume zero bytes before its first field.
  Prove progress by comparing the remaining input first, then the depth of
  inline fields. A recursive path through a variant tag or a collection
  length must consume input before repeating. Tree readers also need a
  descent argument for wrappers that pass the current node to a child.
- Construction of a type with a runtime invariant needs a failure path
  that drops the initialized fields. The prover may assume the invariant
  only on the successful path. The existing permission to decode some
  opaque records does not grant access to private fields in a reflection arm.

Before merging the library codecs, check both directions of compatibility
between the released and reflected binary implementations. Include Core
definitions with opaque identifiers and nested sums. Check the same edited
project using a local database, a shared package and an imported archive.

## Bootstrap and release order

The released compiler builds stage 1 with its own standard library. Stage 1
reads the checkout's standard library and builds stage 2. A compiler feature
can therefore land with a library implementation that uses it while compiler
sources remain compatible with the bootstrap release. Check tools that pair
the bootstrap compiler with checkout sources separately.

The installed release can parse reflection. A representation clause in
the compiler itself needs a release with public representations. Keep
the stage-one bootstrap independent of new syntax until that release.
Migrate opaque IDs, substitutions and capability sets before relying on
an archive built with the new codecs. Merge and release only with explicit
approval.
