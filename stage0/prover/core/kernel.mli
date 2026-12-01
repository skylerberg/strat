val branch :
  State.symbolic_state ->
  Logic.term ->
  then_:(State.symbolic_state -> (State.symbolic_state * 'value) option) ->
  else_:(State.symbolic_state -> (State.symbolic_state * 'value) option) ->
  choose:(Logic.term -> 'value -> 'value -> 'value) ->
  (State.symbolic_state * 'value) option

val when_ :
  State.symbolic_state ->
  Logic.term ->
  (State.symbolic_state -> State.symbolic_state) ->
  State.symbolic_state

val join :
  ?value_type:Types.ty ->
  (State.symbolic_state * Logic.term option) list ->
  (State.symbolic_state * Logic.term option) option

val join_states : State.symbolic_state list -> State.symbolic_state option

val leave_loop_scope :
  outer:State.symbolic_state -> State.symbolic_state list -> State.symbolic_state option

type preserved_validity

val check_preserved_validity :
  State.symbolic_state -> Obligation.location -> preserved_validity -> unit

val havoc :
  State.symbolic_state -> State.changed_part list -> State.symbolic_state * preserved_validity

val forget_changes : State.symbolic_state -> State.changed_part list -> State.symbolic_state
