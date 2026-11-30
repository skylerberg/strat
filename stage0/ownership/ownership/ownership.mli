module Lookups = Lookups

type result = {
  diagnostics : Catalog.diagnostic list;
  must_be_disjoint : (Shared_types.id list * Shared_types.id list) list;
}

val check : Lookups.t -> Path.key -> result
