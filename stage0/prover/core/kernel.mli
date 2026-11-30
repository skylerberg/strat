val branch :
  State.frame ->
  Logic.term ->
  then_:(State.frame -> (State.frame * 'value) option) ->
  else_:(State.frame -> (State.frame * 'value) option) ->
  choose:(Logic.term -> 'value -> 'value -> 'value) ->
  (State.frame * 'value) option

val when_ : State.frame -> Logic.term -> (State.frame -> State.frame) -> State.frame

val join :
  ?value_type:Types.ty ->
  (State.frame * Logic.term option) list ->
  (State.frame * Logic.term option) option

val join_frames : State.frame list -> State.frame option
val leave_loop_scope : outer:State.frame -> State.frame list -> State.frame option

type preserved_validity

val check_preserved_validity : State.frame -> Obligation.location -> preserved_validity -> unit
val havoc : State.frame -> State.changed_part list -> State.frame * preserved_validity
val forget_changes : State.frame -> State.changed_part list -> State.frame
