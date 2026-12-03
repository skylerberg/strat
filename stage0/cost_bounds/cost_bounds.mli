type lookups = Context.lookups = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_recursion_group : Path.t -> Path.t list;
  list_callees : Path.t -> Path.t list;
}

val instrument : lookups -> definition:Path.t -> Mir.t -> Mir.t
val instrument_type : lookups -> path:Path.t -> Mir.t option
