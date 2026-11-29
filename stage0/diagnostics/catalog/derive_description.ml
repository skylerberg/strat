let make code location message : Nodes.description =
  { code = Types code; severity = Error; location; message; notes = [] }

let say text : _ Description.piece list = [ Text text ]
let tick written = [ Description.Text "`"; Build.quote_over written; Text "`" ]

let describe : Derive.t -> Nodes.description = function
  | Not_derivable { at = origin; written } ->
      make Not_derivable (Build.at origin)
        (say
           "Only `Equal`, `Hash`, `Ordered`, `Default`, `Copyable`, `Plain`, \
            `serialization.Serialize`, and `serialization.Deserialize` can be derived, not "
        @ tick written @ say ".")
  | Repeated_derive { at = origin; written } ->
      make Repeated_derive (Build.at origin)
        (say "The type already derives " @ tick written @ say ".")
  | Default_of_sum { at = origin } ->
      make Cannot_derive (Build.at origin)
        (say
           "`Default` is derived as each field's default, so only a record can derive it: no \
            variant of this type is its default. Write the `impl`, which says which variant is.")
  | Deserialize_with_invariant { at = origin } ->
      make Cannot_derive (Build.at origin)
        (say
           "`serialization.Deserialize` cannot be derived for a type with an `invariant`: a value \
            read from data might break the invariant. Write the `impl`, which checks the invariant \
            before constructing the value.")
  | Derived_without_equal { at = origin; written } ->
      make Cannot_derive (Build.at origin)
        (say "Deriving " @ tick written
        @ say " needs `Equal` to be derived too, so that the two agree.")
  | Derived_and_written { at = origin; written } ->
      make Cannot_derive (Build.at origin)
        (say "The type already has a written `impl` of "
        @ tick written
        @ say ", and a type has at most one `impl` of a trait.")
