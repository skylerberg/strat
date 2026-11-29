val lower_assign :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  target:Mir.place ->
  body_index:int ->
  captures:Mir.capture list ->
  is_argument:bool ->
  origin:Core.origin ->
  Places.outcome
