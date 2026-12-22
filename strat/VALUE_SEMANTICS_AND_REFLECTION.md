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

### Derive every operation from the fields

Equality, ordering, and hashing follow from the runtime fields of a type,
opaque or not. No type declares an algorithm of its own. A type whose fields
do not represent its value uniquely has a named method for the comparison of
values, such as `Decimal.is_same_number`. The guide lists these types.

Map is the exception, because its fields hold the insertion order and the
buckets. The language defines equality of two maps as the same keys with equal
values. The compiler writes the comparison as a loop over the entries of one
map that looks up each key in the other with the hash that the entry stores.
A set is a record of one map, so its equality follows. The prover reads the
equality of two maps and of two sets as the equality of their models.

A storage of bytes is compared in one call and hashed in words of eight
bytes, for every type that holds one.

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
3. Check a field loop or initializer once. Bind a fresh type parameter for
   the field and propagate the subject's structural bounds. A homogeneous
   declaration can refine the parameter to its common field type. Core
   retains the binding on the place projection so a borrow has the same
   lifetime and owner as the original place.
4. Distinguish the set of variants from the active variant. Variant names
   and indices are static. The discriminant of a runtime value determines
   which payload may be accessed. A variant union permits only its declared
   subset and preserves the parent sum's tag numbers.
   A named refinement is a shape of its own. Its base is a member that a
   value widens to and that checked construction initializes. An instance
   keeps the refinements in its type arguments, and only layouts erase them.
5. Preserve resolved binders and typed operations in Core. Specialization
   selects the arm and substitutes each field type in its own scope. Ownership and proof analysis
   treat a symbolic traversal as a finite loop. Executable MIR contains the
   concrete projections, branches, calls and constructors. Evaluation,
   call graph construction and code generation use the same expansion.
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
the same ownership and invariant rules as ordinary construction.
A decoded value cannot borrow temporary decoder storage. Proof fields
require proof evidence. Specification-only invariants cannot silently become
unchecked runtime conditions.

### Opacity

Opacity restricts ordinary field access, patterns and constructors outside
the declaring package. Reflection traverses the same fields in every package.
A codec can expose the storage of an opaque type. A type that needs a stable
external format can provide ordinary encoding and decoding functions.

BigInteger stores a sign and unsigned magnitude limbs. Its runtime invariants
reject negative zero and redundant high zero limbs during construction.
Its mathematical value still determines equality and ordering.

## 4. Move serialization into libraries

Prove the design with binary encoding and decoding of the compiler's own
database, then JSON and TOML. Preserve the public entry points where possible.
Library functions choose field names, tags, integer formats, optional-field
handling and custom formats. Reflection supplies only typed decomposition
and construction. Preserve the existing wire format or explicitly version
and invalidate incompatible databases and archives.

[Intrinsic constraints](https://github.com/skylerberg/strat/pull/3237)
and [library codecs](https://github.com/skylerberg/strat/pull/3232)
removed the four codec operations, their bounds, generated bodies and helper
lookup. The compiler uses ordinary binary library functions for persistence.

### Compatibility and verification

An unchanged type retains its binary representation. A desugared Core origin
encodes the variant tag, the node number as a varint and the desugaring tag.
The Core member loops and termination proof records changed shape. Database
payload format 56 invalidates the previous stores and package archives.

A recursive call can wrap a reflected field type in a larger type. The
instantiation checker rejects growth around a cycle. A view alone is
idempotent. A list of views can still grow.

A binary record can consume zero bytes before its first field. The termination
checker tracks both remaining input and the depth of inline fields. A cycle
through an indirect payload needs a separate decrease. The binary decoder
consumes a variant tag or collection length. The tree decoder tracks the
weight of the remaining nodes and reader frames.

## Bootstrap and release order

The released compiler builds stage 1 with its own standard library. Stage 1
reads the checkout's standard library and builds stage 2. A compiler feature
can therefore land with a library implementation that uses it while compiler
sources remain compatible with the bootstrap release. Check tools that pair
the bootstrap compiler with checkout sources separately.
