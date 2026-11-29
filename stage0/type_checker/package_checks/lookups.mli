type t = {
  interface : Interface.Lookups.t;
  names : Names.lookups;
  list_tests : Path.package -> string -> Names.key list;
  list_instantiations : Names.key -> (Names.key * bool) list;
  list_users : Path.t -> Names.declaration Seq.t;
  list_used : Names.key -> Names.declaration list;
  was_unused : Path.t -> bool;
}
