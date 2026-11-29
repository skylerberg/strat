val lower_for :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  lower_block:(Places.context -> Store.t -> Mir.block -> Places.block_outcome) ->
  Places.context ->
  Store.t ->
  loop:Mir.loop ->
  iteration:Mir.iteration ->
  part:Mir.local ->
  elements:Mir.elements option ->
  bindings:Mir.block ->
  body:Mir.block ->
  Places.outcome
