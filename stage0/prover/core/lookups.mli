type t = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_must_be_disjoint : Names.key -> (Core.id list * Core.id list) list;
  list_recursion_group : Path.t -> Path.t list;
  find_termination : Path.t -> Mir.Size_change.verdict;
  may_abort : Path.t -> bool;
  list_proof_group : Path.t -> Path.t list;
  list_contained : Names.key -> Names.key list;
  is_private : Names.key -> bool;
}
