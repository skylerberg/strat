type t = {
  interface : Interface.Lookups.t;
  elaboration : Interface.Lookups.elaboration;
  names : Names.lookups;
  read_resolved : Resolve.section -> Names.key -> Resolve.resolved;
  find_constant_value : Path.t -> Interface.Constants.outcome;
  read_elaborated_interface : Names.key -> Interface.Environment.elaborated_interface;
  read_contract : Names.key -> Core.t;
  read_clause_text : Names.key -> Core.origin -> string;
}
