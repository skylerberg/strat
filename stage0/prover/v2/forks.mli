val lower_fork :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  havoc_provided_mut:(Vc.builder -> Places.context -> Store.t -> Store.t) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  concurrent:bool ->
  branches:Mir.block list ->
  Places.outcome

val lower_resume :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  winner:Mir.local ->
  exits:Mir.early_exit list ->
  Places.outcome

val lower_cancel :
  havoc_provided_mut:(Vc.builder -> Places.context -> Store.t -> Store.t) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  winner:Mir.local ->
  number:int ->
  returned:(Mir.operand * Mir.local) option ->
  Places.outcome
