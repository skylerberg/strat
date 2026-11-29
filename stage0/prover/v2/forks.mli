val lower_fork :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  havoc_provided_mut:(Lower_state.context -> Store.t -> Vc.block * Store.t) ->
  Lower_state.context ->
  Store.t ->
  concurrent:bool ->
  branches:Mir.block list ->
  Vc.block * Lower_state.outcome

val lower_resume :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  Lower_state.context ->
  Store.t ->
  winner:Mir.local ->
  exits:Mir.early_exit list ->
  Vc.block * Lower_state.outcome

val lower_cancel :
  havoc_provided_mut:(Lower_state.context -> Store.t -> Vc.block * Store.t) ->
  Lower_state.context ->
  Store.t ->
  winner:Mir.local ->
  number:int ->
  returned:(Mir.operand * Mir.local) option ->
  Vc.block * Lower_state.outcome
