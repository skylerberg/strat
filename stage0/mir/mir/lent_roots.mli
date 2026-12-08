type root =
  | Outside_call
  | Part_of_parameter of Instructions.local
  | Ends_at_return of Instructions.local

val outlives_call : root list -> bool

val list_roots :
  owns:(Instructions.local -> bool) ->
  is_view:(Types.ty -> bool) ->
  Graph.body ->
  Instructions.place ->
  root list
