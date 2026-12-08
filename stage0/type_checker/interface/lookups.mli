type t = {
  find_interface : Path.t -> Environment.interface option;
  read_interface : Names.key -> Environment.interface;
  read_scope : Names.key -> Environment.known_bounds Environment.scope;
  read_type_facts : Path.t -> Environment.type_facts;
  find_type_facts : Path.t -> Environment.type_facts option;
  find_grant : Path.package -> Path.package -> Environment.grant option;
  find_key : Path.t -> Names.key option;
  find_container : Names.key -> Names.key option;
  list_impls_of_type : Path.package -> Path.t -> (Path.t * Path.t) list;
  list_impls_of_trait : Path.package -> Path.t -> Path.t list;
  list_impls_of_trait_for_type : Path.package -> trait:Path.t -> type_:Path.t -> Path.t list;
  list_contained : Names.key -> Names.key list;
}

type elaboration = {
  interface : t;
  names : Names.lookups;
  read_resolved : Resolve.section -> Names.key -> Resolve.resolved;
  find_constant_value : Path.t -> Constant_value.outcome;
  find_header : Names.key -> Environment.header option;
  find_trait_header : Path.t -> Resolve.trait_header option;
  read_elaborated_interface : Names.key -> Environment.elaborated_interface;
}
