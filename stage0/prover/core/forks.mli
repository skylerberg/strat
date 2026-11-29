val havoc_provided_mut : Places.context -> Store.t -> Store.t

val lower_provide :
  lower_block:(Places.context -> Store.t -> Mir.block -> Places.block_outcome) ->
  Places.context ->
  Store.t ->
  target:Mir.place ->
  provided:Mir.provided list ->
  body:Mir.block ->
  Places.outcome

val lower_fork :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Places.context ->
  Store.t ->
  concurrent:bool ->
  branches:Mir.block list ->
  exits:(Mir.local * Mir.early_exit list) option ->
  Places.outcome

val lower_resume :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Places.context ->
  Store.t ->
  winner:Mir.local ->
  exits:Mir.early_exit list ->
  Places.outcome

val lower_cancel :
  Places.context ->
  Store.t ->
  winner:Mir.local ->
  number:int ->
  returned:(Mir.operand * Mir.local) option ->
  Places.outcome
