type t = {
  interface : Interface.Lookups.t;
  mir : Prover_tree.lookups;
  list_must_be_disjoint : Names.key -> (Mir.node list * Mir.node list) list;
  list_recursion_group : Path.t -> Path.t list;
  find_termination : Path.t -> Size_change.verdict;
  may_abort : Path.t -> bool;
  list_proof_group : Path.t -> Path.t list;
  list_contained : Names.key -> Names.key list;
  read_visibility : Names.key -> Names.visibility;
  find_run : Catalog.Codegen.evaluated -> Obligation.run option;
}
