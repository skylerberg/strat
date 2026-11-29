type fix_places = {
  uses : Core.origin option;
  first_clause : Core.origin option;
  body : Core.origin;
  requires_clauses : (Core.id * Core.origin) list;
}

type t = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_must_be_disjoint : Resolve.Names.key -> (Core.id list * Core.id list) list;
  list_recursion_group : Path.t -> Path.t list;
  find_termination : Path.t -> Mir.Size_change.verdict;
  may_abort : Path.t -> bool;
  list_proof_group : Path.t -> Path.t list;
  list_contained : Resolve.Names.key -> Resolve.Names.key list;
  is_private : Resolve.Names.key -> bool;
  find_fix_places : Resolve.Names.key -> fix_places option;
}
