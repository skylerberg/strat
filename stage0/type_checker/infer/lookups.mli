type t = {
  interface : Interface.Lookups.t;
  elaboration : Interface.Lookups.elaboration;
  names : Resolve.Names.lookups;
  read_resolved : Resolve.section -> Resolve.Names.key -> Resolve.resolved;
  find_constant_value : Path.t -> Interface.Constants.outcome;
  read_elaborated_interface : Resolve.Names.key -> Interface.Environment.elaborated_interface;
  read_contract : Resolve.Names.key -> Core.t;
  read_clause_text : Resolve.Names.key -> Core.origin -> string;
}
