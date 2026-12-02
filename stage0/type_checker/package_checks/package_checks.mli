module Lookups = Lookups

type placed = { key : Names.key; diagnostic : Catalog.diagnostic }
type use = Used | Unused of { is_named : bool }

type check =
  | Sealed of Names.key
  | Impl of Names.key
  | Type of Names.key
  | Instantiation of Names.key
  | Test of Names.key
  | Parameters of Names.key
  | Definition_use of Names.key * use

val list_uses : Core.t -> Path.t list
val list_function_values : Core.t -> Path.t list
val list_instantiations : Names.key -> Core.t -> (Path.t * bool) list
val find_growing_cycles : Lookups.t -> Names.declaration list -> (Names.key * bool) list
val classify_uses : Lookups.t -> Names.declaration list -> (Names.declaration * use) list
val run : Lookups.t -> check -> placed list
