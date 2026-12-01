val read_formula :
  State.symbolic_state ->
  Mir.formula ->
  arguments:Logic.term list ->
  State.symbolic_state * Logic.term

val read_body : State.symbolic_state -> lambdas:Mir.body array -> Mir.body -> State.body_exits
