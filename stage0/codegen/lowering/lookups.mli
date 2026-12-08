type t = {
  interface : Interface.Lookups.t;
  find_constant_value : Path.t -> Interface.Constants.outcome;
  mir : Mir.lookups;
  source : Names.source;
}
