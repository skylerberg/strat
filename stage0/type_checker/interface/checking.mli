type state = {
  lookups : Lookups.t;
  elaboration : Lookups.elaboration;
  key : Resolve.Names.key;
  definition : Resolve.Definition_tree.t;
  elaborated : Environment.elaborated_interface;
  diagnostics : Catalog.diagnostic list ref;
}

val report : state -> Catalog.Typing.t -> unit
val list_bounds : state -> Impls.bounds
val find_evidence : state -> Types.ty -> Types.trait_reference -> Impls.solution option
