val find :
  Interface.Lookups.t ->
  elaboration:Interface.Lookups.elaboration ->
  Resolve.Names.key ->
  definition:Syntax.definition ->
  resolved:Resolve.resolved ->
  capability_uses:Types.capability_set ->
  Catalog.diagnostic list
