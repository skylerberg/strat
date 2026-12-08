val check :
  Context.context ->
  read_moves:(Mir.Graph.body -> Moves.t) ->
  returns_to_caller:bool ->
  function_:Path.t option ->
  allowed_views:Types.viewed list option ->
  Mir.Graph.t ->
  unit
