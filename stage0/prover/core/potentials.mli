val has_declared_potential : State.environment -> Types.ty -> bool
val compute_declared_potential : State.symbolic_state -> Types.ty -> Logic.term -> Logic.term

val spend_declared_potential :
  State.symbolic_state -> Types.ty -> Logic.term -> State.symbolic_state

val spend_enclosing_change :
  before:State.symbolic_state ->
  after:State.symbolic_state ->
  (Logic.term * Mir.place) list ->
  place_type:(State.symbolic_state -> Mir.place -> Types.ty) ->
  read:(State.symbolic_state -> Mir.place -> Logic.term) ->
  State.symbolic_state
