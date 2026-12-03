type lookups = Context.lookups = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_recursion_group : Path.t -> Path.t list;
  list_callees : Path.t -> Path.t list;
}

let instrument = Instrument.instrument
let instrument_type = Type_goals.instrument_type
