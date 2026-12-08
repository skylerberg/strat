type evaluated = Folded of Lowered.data | Run of Ground.ty

val make_evaluated_state :
  ?item:(Lowered.Item.t -> Lowered.Item.t) ->
  Definitions.context ->
  Lowered.Item.t ->
  Lowering.state * Mir.Graph.t * Ground.ty

val compile : Definitions.context -> Lowered.Item.t -> evaluated
val lower_read : Lowering.state -> Path.t -> Types.substitution -> Lowered.place
