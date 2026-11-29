type state = {
  lookups : Lookups.t;
  elaboration : Lookups.elaboration;
  key : Names.key;
  definition : Syntax.definition;
  elaborated : Environment.elaborated_interface;
  diagnostics : Catalog.Interface.t list ref;
}

val report : state -> Catalog.Interface.t -> unit
val list_bounds : state -> Impls.bounds
val find_evidence : state -> Types.ty -> Types.trait_reference -> Impls.solution option
