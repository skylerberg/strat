val check :
  Interface.Lookups.t ->
  Resolve.Names.key ->
  definition:Syntax.definition ->
  resolved:Resolve.resolved ->
  tables:Infer.tables ->
  capability_uses:Types.capability_set ->
  Catalog.diagnostic list
