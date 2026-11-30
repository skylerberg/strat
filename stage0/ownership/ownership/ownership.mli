module Lookups = Lookups

type result = {
  diagnostics : Catalog.diagnostic list;
  must_be_disjoint : (Mir.node list * Mir.node list) list;
}

val check : Lookups.t -> Path.key -> result
