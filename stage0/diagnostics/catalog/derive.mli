type t =
  | Not_derivable of { at : Source.origin; written : Source.origin Description.range }
  | Repeated_derive of { at : Source.origin; written : Source.origin Description.range }
  | Default_of_sum of { at : Source.origin }
  | Deserialize_with_invariant of { at : Source.origin }
  | Derived_without_equal of { at : Source.origin; written : Source.origin Description.range }
  | Derived_and_written of { at : Source.origin; written : Source.origin Description.range }
