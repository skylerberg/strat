val list_application_diagnostics :
  Lookups.t ->
  package:Path.package ->
  list_bounds:Impls.bounds ->
  (Syntax.id * Types.application) list ->
  Catalog.Interface.t list

val list_diagnostics : Lookups.elaboration -> Names.key -> Catalog.Interface.t list
