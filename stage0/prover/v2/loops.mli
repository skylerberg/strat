val lower_while :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  lower_block:(Lower_state.context -> Store.t -> Mir.block -> Vc.block * Lower_state.block_outcome) ->
  Lower_state.context ->
  Store.t ->
  loop:Mir.loop ->
  condition:Mir.block ->
  body:Mir.block ->
  failed:Mir.statement list ->
  compared:Mir.compared option ->
  Vc.block * Lower_state.outcome

val lower_for :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  lower_block:(Lower_state.context -> Store.t -> Mir.block -> Vc.block * Lower_state.block_outcome) ->
  Lower_state.context ->
  Store.t ->
  loop:Mir.loop ->
  iteration:Mir.iteration ->
  part:Mir.local ->
  elements:Mir.elements option ->
  bindings:Mir.block ->
  body:Mir.block ->
  Vc.block * Lower_state.outcome
