val find :
  Interface.Lookups.t ->
  Resolve.Names.key ->
  definition:Syntax.definition ->
  resolved:Resolve.resolved ->
  capability_uses:Types.capability_set ->
  Catalog.diagnostic list
