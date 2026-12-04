type verdict = Moves | Reads | Refused of Catalog.Ownership.t

val decide_move :
  Context.context ->
  Place.t ->
  origin:Source.origin ->
  type_:Types.ty ->
  is_returned:bool ->
  is_captured:bool ->
  is_inside_view:bool ->
  verdict

val analyse : Context.context -> Mir.Graph.body -> Moves.t

val check :
  Context.context ->
  Mir.Graph.t ->
  read_moves:(Mir.Graph.body -> Moves.t) ->
  returns_to_caller:bool ->
  unit
