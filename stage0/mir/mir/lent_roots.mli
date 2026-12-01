type root = Outside_call | Part_of_parameter of Tree.local | Ends_at_return of Tree.local

val outlives_call : root list -> bool

val list_roots :
  owns:(Tree.local -> bool) -> is_view:(Types.ty -> bool) -> Graph.body -> Tree.place -> root list
