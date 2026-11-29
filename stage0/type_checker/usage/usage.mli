val check :
  Interface.Lookups.t ->
  elaboration:Interface.Lookups.elaboration ->
  names:Resolve.Names.lookups ->
  Resolve.Names.key ->
  definition:Resolve.Definition_tree.t ->
  resolved:Resolve.resolved ->
  tables:Infer.tables ->
  capability_uses:Types.capability_set ->
  Catalog.diagnostic list
